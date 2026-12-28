-- sky130 memories under the entity names and ports of the SRAM macros. EMA, RETN and PGEN have no function here.
-- The shared RAM is built from OpenRAM macros and the TCM from DFFRAM macros, because the TCM is read in half a cycle:
-- an OpenRAM macro returns its data after the FALLING clock edge, where the core already needs the next address.

-- === Large SRAM: eight OpenRAM macros of 2 KiB ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sram1p16k_hvt_pg is
    generic (
        INIT_FILE : string := ""
    );
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(11 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p16k_hvt_pg;

architecture sky130 of sram1p16k_hvt_pg is
    component sky130_sram_2kbyte_1rw1r_32x512_8 is
        port (
            clk0   : in  std_logic;
            csb0   : in  std_logic;
            web0   : in  std_logic;
            wmask0 : in  std_logic_vector(3 downto 0);
            addr0  : in  std_logic_vector(8 downto 0);
            din0   : in  std_logic_vector(31 downto 0);
            dout0  : out std_logic_vector(31 downto 0);
            clk1   : in  std_logic;
            csb1   : in  std_logic;
            addr1  : in  std_logic_vector(8 downto 0);
            dout1  : out std_logic_vector(31 downto 0)
        );
    end component;

    constant BANKS : natural := 8;
    type words_t is array (0 to BANKS - 1) of std_logic_vector(31 downto 0);

    -- Select, clock and read data of each bank
    signal sel    : std_logic_vector(BANKS - 1 downto 0);
    signal ck     : std_logic_vector(BANKS - 1 downto 0);
    signal dout   : words_t;

    -- Bank of the last access
    signal bank_q : unsigned(2 downto 0);
begin
    assert INIT_FILE = ""
        report "sram1p16k_hvt_pg: a sky130 RAM has no initial contents"
        severity failure;

    bank_proc: process (CLK)
    begin
        if rising_edge(CLK) then
            if CEN = '0' then
                bank_q <= unsigned(A(11 downto 9));
            end if;
        end if;
    end process;

    Q <= dout(to_integer(bank_q));

    -- Every clock edge destroys the output of a macro, so a bank gets a clock only when it is accessed
    banks_gen: for b in 0 to BANKS - 1 generate
        sel(b) <= '1' when CEN = '0' and unsigned(A(11 downto 9)) = b else '0';

        cg: entity work.ClkGate
            port map (
                ClkIn  => CLK,
                En     => sel(b),
                ClkOut => ck(b)
            );

        ram: component sky130_sram_2kbyte_1rw1r_32x512_8
            port map (
                clk0   => ck(b),
                csb0   => not sel(b),
                web0   => GWEN,
                wmask0 => not WEN,
                addr0  => A(8 downto 0),
                din0   => D,
                dout0  => dout(b),
                clk1   => '0',
                csb1   => '1',
                addr1  => (others => '0'),
                dout1  => open
            );
    end generate;
end sky130;

-- === Small SRAM: eight DFFRAM macros of 1 KiB ===
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sram1p8k_hvt_pg is
    port (
        Q    : out std_logic_vector(31 downto 0);
        CLK  : in  std_logic;
        CEN  : in  std_logic;
        WEN  : in  std_logic_vector(3 downto 0);
        A    : in  std_logic_vector(10 downto 0);
        D    : in  std_logic_vector(31 downto 0);
        EMA  : in  std_logic_vector(2 downto 0);
        GWEN : in  std_logic;
        RETN : in  std_logic;
        PGEN : in  std_logic
    );
end sram1p8k_hvt_pg;

architecture sky130 of sram1p8k_hvt_pg is
    component \RAM256\ is
        port (
            \CLK\ : in  std_logic;
            \EN0\ : in  std_logic;
            \WE0\ : in  std_logic_vector(3 downto 0);
            \A0\  : in  std_logic_vector(7 downto 0);
            \Di0\ : in  std_logic_vector(31 downto 0);
            \Do0\ : out std_logic_vector(31 downto 0)
        );
    end component;

    constant BANKS : natural := 8;
    type words_t is array (0 to BANKS - 1) of std_logic_vector(31 downto 0);

    -- One clock for all banks
    signal ck        : std_logic;
    signal access_en : std_logic;

    -- Inputs held for the macros
    signal en_l   : std_logic_vector(BANKS - 1 downto 0);
    signal we_l   : std_logic_vector(3 downto 0);
    signal a_l    : std_logic_vector(7 downto 0);
    signal d_q    : std_logic_vector(31 downto 0);

    -- Read data, and bank of the last access
    signal dout   : words_t;
    signal bank_q : unsigned(2 downto 0);
begin
    -- A macro without a select clears its output, so the clock stops between accesses and Q holds
    access_en <= not CEN;

    cg: entity work.ClkGate
        port map (
            ClkIn  => CLK,
            En     => access_en,
            ClkOut => ck
        );

    -- The macros write through latches: address and enables must hold while the clock is high, but the tile changes them
    -- at the falling edge. These latches hold them.
    hold_proc: process (all)
    begin
        if ck = '0' then
            for b in 0 to BANKS - 1 loop
                en_l(b) <= '0';
                if unsigned(A(10 downto 8)) = b then
                    en_l(b) <= '1';
                end if;
            end loop;
            we_l <= not (WEN or (3 downto 0 => GWEN));
            a_l  <= A(7 downto 0);
        end if;
    end process;

    -- The storage latches stay open until the next clock pulse, so the write data must hold until then
    data_proc: process (ck)
    begin
        if rising_edge(ck) then
            d_q    <= D;
            bank_q <= unsigned(A(10 downto 8));
        end if;
    end process;

    Q <= dout(to_integer(bank_q));

    banks_gen: for b in 0 to BANKS - 1 generate
        ram: component \RAM256\
            port map (
                \CLK\ => ck,
                \EN0\ => en_l(b),
                \WE0\ => we_l,
                \A0\  => a_l,
                \Di0\ => d_q,
                \Do0\ => dout(b)
            );
    end generate;
end sky130;
