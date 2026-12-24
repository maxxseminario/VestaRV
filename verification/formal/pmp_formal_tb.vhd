-- VestaRV: wrapper bench for the grant properties of pmp_unit
-- Drives three PMP configurations and marks when the outputs are settled
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity pmp_formal_tb is end entity;

architecture tb of pmp_formal_tb is
    -- === Signal declarations ===
    -- PMP settings and accesses
    signal cfg_flat  : std_logic_vector(127 downto 0) := (others => '0');
    signal addr_flat : std_logic_vector(479 downto 0) := (others => '0');
    signal f_addr    : std_logic_vector(31 downto 0)  := (others => '0');
    signal d_addr    : std_logic_vector(31 downto 0)  := (others => '0');
    signal f_priv_m  : std_logic := '1';
    signal d_priv_m  : std_logic := '1';
    signal d_read    : std_logic := '0';
    signal d_write   : std_logic := '0';

    -- Fetch and data grants of the three instances
    signal f16  : std_logic;
    signal d16  : std_logic;
    signal f8   : std_logic;
    signal d8   : std_logic;
    signal foff : std_logic;
    signal doff : std_logic;

    -- Low until the first pattern has settled
    signal settled   : std_logic := '0';

    -- High only when inputs and outputs are settled; every property must check it
    signal sample    : std_logic := '0';

    -- Tell the properties where the data address lies in the tested region
    signal napot_in  : std_logic := '0';
    signal napot_out : std_logic := '0';
    signal tor_in    : std_logic := '0';
    signal tor_at_hi : std_logic := '0';

    -- Region limits
    signal napot_lo : std_logic_vector(31 downto 0) := (others=>'0');
    signal napot_hi : std_logic_vector(31 downto 0) := (others=>'0');
    signal tor_hi   : std_logic_vector(31 downto 0) := (others=>'0');

    -- Address matching modes of an entry
    constant A_TOR   : std_logic_vector(1 downto 0) := "01";
    constant A_NAPOT : std_logic_vector(1 downto 0) := "11";

    -- Sets the mode and permissions of entry 0
    procedure set_e0(
        signal cfg : out std_logic_vector(127 downto 0);
        a          : std_logic_vector(1 downto 0);
        x          : std_logic;
        w          : std_logic;
        r          : std_logic) is
        variable v : std_logic_vector(127 downto 0) := (others => '0');
    begin
        v(4 downto 3) := a;
        v(2) := x;
        v(1) := w;
        v(0) := r;
        cfg <= v;
    end procedure;
begin
    -- === Devices under test ===
    -- All entries in use
    dut16 : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 16
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            f16,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            d16
        );

    -- Lower half of the entries in use
    dut8  : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 8
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            f8,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            d8
        );

    -- PMP switched off
    dutoff: entity work.pmp_unit
        generic map (
            ENABLE_PMP  => false,
            PMP_ENTRIES => 16
        )
        port map (
            cfg_flat,
            addr_flat,
            f_addr,
            f_priv_m,
            foff,
            d_addr,
            d_priv_m,
            d_read,
            d_write,
            doff
        );

    -- === Test sequence ===
    -- Steps through the directed cases
    stim : process
        procedure step is begin
            -- Let the outputs settle, then pulse the sample signal
            wait for 700 ps;
            sample <= '1';
            wait for 100 ps;
            sample <= '0';
            wait for 200 ps;
        end procedure;
    begin
        -- First pattern, then outputs are settled
        cfg_flat <= (others => '0');
        addr_flat <= (others => '0');
        d_read <= '1';
        d_write <= '0';
        d_priv_m <= '1';
        f_priv_m <= '1';
        step;
        settled <= '1';
        step;

        -- No entries, machine mode: granted
        d_priv_m <= '1';
        f_priv_m <= '1';
        step;

        -- No entries, user mode: denied
        d_priv_m <= '0';
        f_priv_m <= '0';
        step;

        -- Matching entry without permissions: denied
        set_e0(cfg_flat, A_NAPOT, '0', '0', '0');
        addr_flat(31 downto 0) <= x"00000FFF";
        d_addr <= x"00001000";
        step;

        -- Matching entry with permissions: granted
        set_e0(cfg_flat, A_NAPOT, '1', '1', '1');
        step;

        -- The same two cases with a top-of-range entry
        set_e0(cfg_flat, A_TOR, '0', '0', '0');
        addr_flat(31 downto 0) <= x"00001000";
        d_addr <= x"00000004";
        step;
        set_e0(cfg_flat, A_TOR, '1', '1', '1');
        step;

        -- Write, read with write, and fetch
        d_read <= '0';
        d_write <= '1';
        step;
        d_read <= '1';
        d_write <= '1';
        step;
        f_addr <= x"00000004";
        step;

        -- Only upper entries set: the smaller unit must ignore them
        cfg_flat <= (others => '0');
        cfg_flat(68 downto 67) <= A_NAPOT;
        cfg_flat(66) <= '1';
        cfg_flat(65) <= '1';
        cfg_flat(64) <= '1';
        d_priv_m <= '0';
        f_priv_m <= '0';
        step;
        step;

        -- Back to machine mode with no entries
        cfg_flat <= (others => '0');
        d_priv_m <= '1';
        f_priv_m <= '1';
        step;

        -- === Region limits ===
        -- Power-of-two region with all permissions
        napot_lo <= x"00001000";
        napot_hi <= x"0000100F";
        set_e0(cfg_flat, A_NAPOT, '1', '1', '1');
        addr_flat(29 downto 0) <= "00" & x"0000401";
        d_priv_m <= '0';
        f_priv_m <= '0';
        d_read <= '1';
        d_write <= '0';

        -- Inside: granted
        d_addr <= x"00001000";
        napot_in <= '1';
        step;
        d_addr <= x"00001008";
        step;
        d_addr <= x"0000100C";
        step;

        -- Outside: denied
        napot_in <= '0';
        napot_out <= '1';
        d_addr <= x"00000FFC";
        step;
        d_addr <= x"00001010";
        step;
        d_addr <= x"00002000";
        step;
        napot_out <= '0';

        -- Top-of-range region that starts at address 0
        cfg_flat <= (others => '0');
        step;
        set_e0(cfg_flat, A_TOR, '1', '1', '1');
        addr_flat(29 downto 0) <= "00" & x"0000400";
        tor_hi <= x"00001000";

        -- Inside
        tor_in <= '1';
        d_addr <= x"00000000";
        step;
        d_addr <= x"00000FFC";
        step;

        -- The top address itself is outside the region
        tor_in <= '0';
        tor_at_hi <= '1';
        d_addr <= x"00001000";
        step;
        tor_at_hi <= '0';
        d_addr <= x"00001004";
        step;
        napot_in <= '0';
        tor_in <= '0';
        cfg_flat <= (others => '0');
        step;

        report "pmp_formal_tb: stimulus complete" severity note;
        wait;
    end process;
end architecture;
