-- VestaRV: PMP unit testbench
-- Checks address matching, entry priority and permissions of pmp_unit
-- Three instances share one set of entries: 16 entries, 8 entries and PMP off

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;

entity pmp_unit_tb is
end entity;

architecture tb of pmp_unit_tb is
    -- === Signal declarations ===
    -- PMP entries
    signal cfg_flat  : std_logic_vector(127 downto 0) := (others => '0');
    signal addr_flat : std_logic_vector(479 downto 0) := (others => '0');

    -- Fetch and data accesses
    signal f_addr   : std_logic_vector(31 downto 0) := (others => '0');
    signal f_priv_m : std_logic := '1';
    signal d_addr   : std_logic_vector(31 downto 0) := (others => '0');
    signal d_priv_m : std_logic := '1';
    signal d_read   : std_logic := '0';
    signal d_write  : std_logic := '0';

    -- Grants of each instance
    signal f16  : std_logic;
    signal d16  : std_logic;
    signal f8   : std_logic;
    signal d8   : std_logic;
    signal foff : std_logic;
    signal doff : std_logic;

    -- Counts the checks
    shared variable sb : scoreboard;
begin
    -- === Devices under test ===
    -- All 16 entries
    dut16 : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 16
        )
        port map (
            pmp_cfg_flat  => cfg_flat,
            pmp_addr_flat => addr_flat,
            f_addr        => f_addr,
            f_priv_m      => f_priv_m,
            f_grant       => f16,
            d_addr        => d_addr,
            d_priv_m      => d_priv_m,
            d_read        => d_read,
            d_write       => d_write,
            d_grant       => d16
        );

    -- Only 8 entries: the upper half must have no effect
    dut8 : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => true,
            PMP_ENTRIES => 8
        )
        port map (
            pmp_cfg_flat  => cfg_flat,
            pmp_addr_flat => addr_flat,
            f_addr        => f_addr,
            f_priv_m      => f_priv_m,
            f_grant       => f8,
            d_addr        => d_addr,
            d_priv_m      => d_priv_m,
            d_read        => d_read,
            d_write       => d_write,
            d_grant       => d8
        );

    -- PMP off: everything is granted
    dutoff : entity work.pmp_unit
        generic map (
            ENABLE_PMP  => false,
            PMP_ENTRIES => 16
        )
        port map (
            pmp_cfg_flat  => cfg_flat,
            pmp_addr_flat => addr_flat,
            f_addr        => f_addr,
            f_priv_m      => f_priv_m,
            f_grant       => foff,
            d_addr        => d_addr,
            d_priv_m      => d_priv_m,
            d_read        => d_read,
            d_write       => d_write,
            d_grant       => doff
        );

    -- === Test sequence ===
    -- Runs all phases
    stim : process
        -- Let the outputs settle
        procedure settle is
        begin
            wait for 1 ns;
        end procedure;

        -- Clear all entries
        -- The bench sets entries directly, so it can create ones that software cannot
        procedure clear_bank is
        begin
            cfg_flat  <= (others => '0');
            addr_flat <= (others => '0');
            settle;
        end procedure;

        -- Writes one entry of the configuration bank
        procedure set_cfg(
            i : integer;
            v : std_logic_vector(7 downto 0)) is
        begin
            cfg_flat(8*i+7 downto 8*i) <= v;
        end procedure;

        -- Writes one entry of the address bank
        procedure set_addr(
            i : integer;
            v : unsigned(29 downto 0)) is
        begin
            addr_flat(30*i+29 downto 30*i) <= std_logic_vector(v);
        end procedure;

        -- Address value of a boundary
        -- The variable is needed because VHDL-93 cannot slice a function call
        function wa(byte_addr : integer) return unsigned is
            variable t : unsigned(31 downto 0);
        begin
            t := to_unsigned(byte_addr, 32);
            return t(31 downto 2);
        end function;

        -- Address value of a power-of-two region
        function napot(
            base : integer;
            size : integer) return unsigned is
        begin
            return to_unsigned(base/4 + (size/8 - 1), 30);
        end function;

        -- Region that covers all addresses
        constant NAPOT_ALL : unsigned(29 downto 0) := (others => '1');

        -- Compares one grant
        procedure expect(
            name : string;
            got  : std_logic;
            exp  : std_logic) is
        begin
            sb.check(got = exp, name & "  got=" & std_logic'image(got) & "  expected=" & std_logic'image(exp));
        end procedure;

        -- Data access on the 16-entry instance
        procedure dchk(
            name      : string;
            priv      : std_logic;
            rd        : std_logic;
            wr        : std_logic;
            byte_addr : integer;
            exp       : std_logic) is
        begin
            d_priv_m <= priv;
            d_read   <= rd;
            d_write  <= wr;
            d_addr   <= std_logic_vector(to_unsigned(byte_addr, 32));
            settle;
            expect(name, d16, exp);
        end procedure;

        -- Fetch access on the 16-entry instance
        procedure fchk(
            name      : string;
            priv      : std_logic;
            byte_addr : integer;
            exp       : std_logic) is
        begin
            f_priv_m <= priv;
            f_addr   <= std_logic_vector(to_unsigned(byte_addr, 32));
            settle;
            expect(name, f16, exp);
        end procedure;

        -- Data access on the 8-entry instance
        procedure dchk8(
            name      : string;
            priv      : std_logic;
            rd        : std_logic;
            wr        : std_logic;
            byte_addr : integer;
            exp       : std_logic) is
        begin
            d_priv_m <= priv;
            d_read   <= rd;
            d_write  <= wr;
            d_addr   <= std_logic_vector(to_unsigned(byte_addr, 32));
            settle;
            expect(name, d8, exp);
        end procedure;

        -- Data and fetch access with PMP off
        procedure offchk(
            name      : string;
            priv      : std_logic;
            rd        : std_logic;
            wr        : std_logic;
            byte_addr : integer) is
        begin
            d_priv_m <= priv;
            f_priv_m <= priv;
            d_read   <= rd;
            d_write  <= wr;
            d_addr   <= std_logic_vector(to_unsigned(byte_addr, 32));
            f_addr   <= std_logic_vector(to_unsigned(byte_addr, 32));
            settle;
            expect(name & ".d", doff, '1');
            expect(name & ".f", foff, '1');
        end procedure;


        -- No entries: machine mode is granted, user mode denied
        procedure test_no_entries is
        begin
            clear_bank;
            dchk("P0.M.read",   '1', '1', '0', 16#00008000#, '1');
            dchk("P0.M.write",  '1', '0', '1', 16#00008000#, '1');
            dchk("P0.U.read",   '0', '1', '0', 16#00008000#, '0');
            dchk("P0.U.write",  '0', '0', '1', 16#00008000#, '0');
            fchk("P0.M.fetch",  '1',           16#00008000#, '1');
            fchk("P0.U.fetch",  '0',           16#00008000#, '0');
        end procedure;

        -- Top-of-range regions; the third entry is off but still sets the base of the fourth
        procedure test_top_of_range is
        begin
            clear_bank;
            set_cfg(0, x"0F");
            set_addr(0, wa(16#00001000#));
            set_cfg(1, x"08");
            set_addr(1, wa(16#00002000#));
            set_cfg(2, x"00");
            set_addr(2, wa(16#00003000#));
            set_cfg(3, x"0D");
            set_addr(3, wa(16#00004000#));
            settle;

            -- The first region starts at address 0
            dchk("P1.tor0.base0",   '0', '1', '0', 16#00000000#, '1');
            dchk("P1.tor0.inside",  '0', '1', '0', 16#00000FFC#, '1');

            -- The top address belongs to the next region
            dchk("P1.tor1.deny",    '0', '1', '0', 16#00001000#, '0');
            dchk("P1.tor1.deny.hi", '0', '1', '0', 16#00001FFC#, '0');

            -- An unlocked entry does not limit machine mode
            dchk("P1.tor1.M",       '1', '1', '0', 16#00001000#, '1');

            -- Hole between two regions
            dchk("P1.hole.U",       '0', '1', '0', 16#00002000#, '0');
            dchk("P1.hole.M",       '1', '1', '0', 16#00002000#, '1');

            -- Region that starts at the address of an entry that is off
            dchk("P1.tor3.base",    '0', '1', '0', 16#00003000#, '1');
            dchk("P1.tor3.top",     '0', '1', '0', 16#00003FFC#, '1');
            dchk("P1.tor3.above",   '0', '1', '0', 16#00004000#, '0');
            dchk("P1.tor3.below",   '0', '1', '0', 16#00002FFC#, '0');

            -- Read and execute, but no write
            dchk("P1.tor3.write",   '0', '0', '1', 16#00003000#, '0');
            fchk("P1.tor3.fetch",   '0',           16#00003000#, '1');
        end procedure;

        -- Four-byte region
        procedure test_four_bytes is
        begin
            clear_bank;
            set_cfg(0, x"13");
            set_addr(0, wa(16#00008000#));
            settle;
            dchk("P2.na4.hit",      '0', '1', '0', 16#00008000#, '1');
            dchk("P2.na4.hit.wr",   '0', '0', '1', 16#00008000#, '1');
            dchk("P2.na4.next",     '0', '1', '0', 16#00008004#, '0');
            dchk("P2.na4.prev",     '0', '1', '0', 16#00007FFC#, '0');

            -- All bytes of the word match
            dchk("P2.na4.byte3",    '0', '1', '0', 16#00008003#, '1');

            -- No execute permission
            fchk("P2.na4.fetch",    '0',           16#00008000#, '0');
        end procedure;

        -- Power-of-two regions of growing size
        procedure test_power_of_two is
        begin
            clear_bank;
            set_cfg(0, x"1F");
            set_addr(0, napot(16#00010000#, 8));
            settle;
            dchk("P3.n8.lo",        '0', '1', '0', 16#00010000#, '1');
            dchk("P3.n8.hi",        '0', '1', '0', 16#00010004#, '1');
            dchk("P3.n8.over",      '0', '1', '0', 16#00010008#, '0');
            dchk("P3.n8.under",     '0', '1', '0', 16#0000FFFC#, '0');

            -- 16 bytes
            set_addr(0, napot(16#00010000#, 16));
            settle;
            dchk("P3.n16.lo",       '0', '1', '0', 16#00010000#, '1');
            dchk("P3.n16.hi",       '0', '1', '0', 16#0001000C#, '1');
            dchk("P3.n16.over",     '0', '1', '0', 16#00010010#, '0');
            dchk("P3.n16.under",    '0', '1', '0', 16#0000FFFC#, '0');

            -- 4 KB
            set_addr(0, napot(16#00020000#, 4096));
            settle;
            dchk("P3.n4k.lo",       '0', '1', '0', 16#00020000#, '1');
            dchk("P3.n4k.mid",      '0', '1', '0', 16#00020800#, '1');
            dchk("P3.n4k.hi",       '0', '1', '0', 16#00020FFC#, '1');
            dchk("P3.n4k.over",     '0', '1', '0', 16#00021000#, '0');
            dchk("P3.n4k.under",    '0', '1', '0', 16#0001FFFC#, '0');

            -- All addresses
            set_addr(0, NAPOT_ALL);
            settle;
            dchk("P3.nall.zero",    '0', '1', '0', 16#00000000#, '1');
            dchk("P3.nall.mid",     '0', '1', '0', 16#40000000#, '1');
            fchk("P3.nall.fetch",   '0',           16#00008000#, '1');
        end procedure;

        -- The lowest matching entry decides: a deny is not overruled
        procedure test_deny_first is
        begin
            clear_bank;
            set_cfg(0, x"18");
            set_addr(0, napot(16#00030000#, 4096));
            set_cfg(1, x"1F");
            set_addr(1, NAPOT_ALL);
            settle;
            dchk("P4a.inside.deny", '0', '1', '0', 16#00030000#, '0');
            dchk("P4a.inside.top",  '0', '1', '0', 16#00030FFC#, '0');
            fchk("P4a.inside.fetch",'0',           16#00030000#, '0');

            -- Outside the first region the second entry decides
            dchk("P4a.outside",     '0', '1', '0', 16#00040000#, '1');
        end procedure;

        -- The lowest matching entry decides: a grant is not revoked
        procedure test_grant_first is
        begin
            clear_bank;
            set_cfg(0, x"13");
            set_addr(0, wa(16#00050000#));
            set_cfg(1, x"18");
            set_addr(1, NAPOT_ALL);
            settle;
            dchk("P4b.hit.grant",   '0', '1', '0', 16#00050000#, '1');
            dchk("P4b.hit.write",   '0', '0', '1', 16#00050000#, '1');

            -- One word further only the deny entry matches
            dchk("P4b.next.deny",   '0', '1', '0', 16#00050004#, '0');
        end procedure;

        -- An entry limits machine mode only when it is locked
        procedure test_lock is
        begin
            clear_bank;
            set_cfg(0, x"18");
            set_addr(0, napot(16#00060000#, 4096));
            settle;
            dchk("P5.unlocked.M",   '1', '1', '0', 16#00060000#, '1');
            dchk("P5.unlocked.U",   '0', '1', '0', 16#00060000#, '0');
            fchk("P5.unlocked.Mf",  '1',           16#00060000#, '1');

            -- Same region, locked
            set_cfg(0, x"98");
            settle;
            dchk("P5.locked.M",     '1', '1', '0', 16#00060000#, '0');
            dchk("P5.locked.Mw",    '1', '0', '1', 16#00060000#, '0');
            fchk("P5.locked.Mf",    '1',           16#00060000#, '0');
            dchk("P5.locked.U",     '0', '1', '0', 16#00060000#, '0');

            -- A locked entry has no effect outside its region
            dchk("P5.locked.Mout",  '1', '1', '0', 16#00070000#, '1');

            -- A locked entry with read permission
            set_cfg(0, x"99");
            settle;
            dchk("P5.lockedR.Mr",   '1', '1', '0', 16#00060000#, '1');
            dchk("P5.lockedR.Mw",   '1', '0', '1', 16#00060000#, '0');
        end procedure;

        -- Each permission on its own; an atomic access needs read and write
        procedure test_permissions is
        begin
            clear_bank;
            set_addr(0, NAPOT_ALL);
            set_cfg(0, x"99");
            settle;
            dchk("P6.R.read",       '0', '1', '0', 16#00008000#, '1');
            dchk("P6.R.write",      '0', '0', '1', 16#00008000#, '0');
            dchk("P6.R.amo",        '0', '1', '1', 16#00008000#, '0');
            fchk("P6.R.fetch",      '0',           16#00008000#, '0');

            -- Read and write
            set_cfg(0, x"9B");
            settle;
            dchk("P6.RW.read",      '0', '1', '0', 16#00008000#, '1');
            dchk("P6.RW.write",     '0', '0', '1', 16#00008000#, '1');
            dchk("P6.RW.amo",       '0', '1', '1', 16#00008000#, '1');
            fchk("P6.RW.fetch",     '0',           16#00008000#, '0');

            -- Execute only
            set_cfg(0, x"9C");
            settle;
            dchk("P6.X.read",       '0', '1', '0', 16#00008000#, '0');
            dchk("P6.X.write",      '0', '0', '1', 16#00008000#, '0');
            fchk("P6.X.fetch",      '0',           16#00008000#, '1');
            fchk("P6.X.fetchM",     '1',           16#00008000#, '1');

            -- All permissions
            set_cfg(0, x"9F");
            settle;
            dchk("P6.RWX.amo",      '0', '1', '1', 16#00008000#, '1');
            fchk("P6.RWX.fetch",    '0',           16#00008000#, '1');
        end procedure;

        -- Upper entries count only on the 16-entry instance
        procedure test_entry_count is
        begin
            clear_bank;
            set_cfg(8, x"1F");
            set_addr(8, NAPOT_ALL);
            settle;
            dchk ("P7.e8.dut16.U",  '0', '1', '0', 16#00008000#, '1');
            dchk8("P7.e8.dut8.U",   '0', '1', '0', 16#00008000#, '0');
            dchk8("P7.e8.dut8.M",   '1', '1', '0', 16#00008000#, '1');

            clear_bank;
            set_cfg(12, x"1F");
            set_addr(12, NAPOT_ALL);
            settle;
            dchk ("P7.e12.dut16.U", '0', '1', '0', 16#00008000#, '1');
            dchk8("P7.e12.dut8.U",  '0', '1', '0', 16#00008000#, '0');

            -- A low entry counts on both
            clear_bank;
            set_cfg(0, x"1F");
            set_addr(0, NAPOT_ALL);
            settle;
            dchk ("P7.e0.dut16.U",  '0', '1', '0', 16#00008000#, '1');
            dchk8("P7.e0.dut8.U",   '0', '1', '0', 16#00008000#, '1');
        end procedure;

        -- PMP off: always granted, even against a deny entry
        procedure test_pmp_off is
        begin
            clear_bank;
            set_cfg(0, x"98");
            set_addr(0, NAPOT_ALL);
            settle;
            offchk("P8.denyall.U", '0', '1', '1', 16#00008000#);
            offchk("P8.denyall.M", '1', '1', '1', 16#00008000#);

            clear_bank;
            offchk("P8.empty.U",   '0', '1', '0', 16#00008000#);
            offchk("P8.empty.M",   '1', '0', '1', 16#00008000#);
        end procedure;
    begin
        test_no_entries;
        test_top_of_range;
        test_four_bytes;
        test_power_of_two;
        test_deny_first;
        test_grant_first;
        test_lock;
        test_permissions;
        test_entry_count;
        test_pmp_off;
        settle;
        sb.finish("PMP_UNIT_TB");
        wait;
    end process;
end architecture;
