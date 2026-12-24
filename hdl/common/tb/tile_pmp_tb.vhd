-- VestaRV: PMP and privilege checks on a tile behind the shared-memory arbiter
-- Runs random programs, PMP settings, traps, debug halts and bus stalls
-- A model of the privileged specification judges every fetch and data access
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity tile_pmp_tb is
    generic (
        SEED     : positive := 1;
        IF_AHEAD : boolean  := true;
        -- Resets, each with a new program, and trap handler visits in each
        RUNS     : natural  := 24;
        VISITS   : positive := 20;
        -- Withholds one kind of event, so that the run must fail
        NO_DRETM : boolean  := false
    );
end entity;

architecture sim of tile_pmp_tb is
    -- === Constants and types ===
    -- Shared address width, bus masters and PMP entries
    constant AW : natural := 15;
    -- Bus masters: the tile and three others
    constant N  : natural := 4;
    constant ENTRIES : natural := 11;

    -- Words, program images and address lists
    subtype word_t is std_logic_vector(31 downto 0);
    subtype half_t is std_logic_vector(15 downto 0);
    subtype byte_t is std_logic_vector(7 downto 0);
    type words_t is array (natural range <>) of word_t;
    type image_t is array (0 to 2047) of half_t;
    type starts_t is array (0 to 255) of natural;

    -- Program map in bytes; the TCM holds a copy of the handler and the field
    constant HANDLER_AT : natural := 16#200#;
    -- Memory of the debugger, with its program buffer and entry page
    constant AREA_AT    : natural := 16#480#;
    constant BUFFER_AT  : natural := 16#484#;
    constant BUFFER_END : natural := BUFFER_AT + 17 * 4;
    constant DEBUG_AT   : natural := 16#580#;
    constant DEBUG_END  : natural := DEBUG_AT + 64 * 4;
    -- Code that traps, halts and interrupts land in
    constant FIELD_AT   : natural := 16#800#;
    constant FIELD_LEN  : natural := 16#100#;
    constant TCM        : natural := 16#8000#;
    -- Shared data; the TCM has its own data area
    constant DATA_AT    : natural := 16#2000#;
    constant IO         : natural := 16#10000#;

    -- Bench registers: each read returns a new random value
    constant R_CFG     : natural := 16#00#;
    constant R_ADDR    : natural := 16#80#;
    constant R_MEPC    : natural := 16#40#;
    constant R_MSTATUS : natural := 16#44#;
    constant R_POINTER : natural := 16#48#;
    constant R_DCSR    : natural := 16#4C#;
    -- A write tells the bench where the hart halted
    constant R_DPC     : natural := 16#50#;
    -- A write drops the interrupt lines
    constant R_CAUSE   : natural := 16#54#;
    constant R_START   : natural := 16#58#;
    -- Setting that locks an entry without permissions
    constant R_LOCK    : natural := 16#5C#;
    -- Address for the debugger to access, and one for it to go on at
    constant R_PEEK    : natural := 16#60#;
    constant R_LEAP    : natural := 16#64#;

    -- Changes of privilege or debug mode that the monitor counts
    type event_t is (
        BOOT,
        TRAP_ENTRY,
        MRET_M,
        MRET_U,
        DEBUG_ENTRY,
        DRET_M,
        DRET_U
    );
    type counts_t is array (event_t) of natural;

    -- === Signal declarations ===
    -- Clock, reset and the program under test
    signal clk     : std_logic := '0';
    signal stopped : boolean := false;
    signal resetn  : std_logic := '0';
    signal image   : image_t := (others => x"0001");
    signal starts  : starts_t;
    signal n_starts : natural := 1;
    -- Instructions in and around the code of the debugger
    signal borders  : starts_t;
    signal n_borders : natural := 1;
    -- This run locks the entries of the handlers
    signal locked  : boolean := false;

    -- Requests to the tile and progress of the run
    signal line        : std_logic_vector(0 to 2) := "000";
    signal haltreq     : std_logic := '0';
    signal halted      : std_logic := '0';
    signal load        : natural := 0;
    signal started     : std_logic := '0';
    signal visited     : natural := 0;
    signal bus_fails   : natural := 0;
    signal model_fails : natural := 0;

    -- Shared bus
    signal req        : std_logic_vector(N-1 downto 0) := (others => '0');
    signal gnt        : std_logic_vector(N-1 downto 0) := (others => '0');
    signal done       : std_logic_vector(N-1 downto 0) := (others => '0');
    signal scfail     : std_logic_vector(N-1 downto 0) := (others => '0');
    signal resv       : std_logic_vector(N-1 downto 0) := (others => '0');
    signal lock       : std_logic_vector(N-1 downto 0) := (others => '0');
    signal we         : std_logic_vector(4*N-1 downto 0)  := (others => '0');
    signal addr       : std_logic_vector(AW*N-1 downto 0) := (others => '0');
    signal wdata      : std_logic_vector(32*N-1 downto 0) := (others => '0');
    signal lrsc       : std_logic_vector(2*N-1 downto 0)  := (others => '0');
    signal rdata      : word_t := (others => '0');
    signal s_wdata    : word_t := (others => '0');
    signal s_rdata    : word_t := (others => '0');
    signal s_en       : std_logic;
    signal s_stall    : std_logic;
    signal s_we       : std_logic_vector(3 downto 0);
    signal s_we_ok    : std_logic_vector(3 downto 0);
    signal s_addr     : std_logic_vector(AW-1 downto 0);
    signal s_owner    : std_logic_vector(1 downto 0);
    signal stall_n    : natural := 0;
    signal other_req  : std_logic_vector(N-1 downto 1) := (others => '0');
    signal other_addr : std_logic_vector(AW*N-1 downto AW) := (others => '0');

    -- Signals inside the core that the monitor looks at
    signal core_resetn : std_logic;
    signal core_en     : std_logic;
    signal dispatch    : std_logic;
    signal half_fetch  : std_logic;
    signal refused     : std_logic;
    signal in_trap     : std_logic;
    signal in_vector   : std_logic;
    signal in_mret     : std_logic;
    signal in_halt     : std_logic;
    signal in_dret     : std_logic;
    signal debugging   : std_logic;
    signal priv_m      : std_logic;
    signal memory_op   : std_logic;
    signal data_op     : std_logic;
    signal data_deny   : std_logic;
    signal data_rd     : std_logic;
    signal data_wr     : std_logic;
    signal mprv        : std_logic;
    signal refused_at  : word_t;
    signal pc          : word_t;
    signal bus_addr    : word_t;
    signal word32      : word_t;
    signal word16      : word_t;
    signal data_at_v   : word_t;
    signal cfg         : std_logic_vector(127 downto 0);
    signal addrs       : std_logic_vector(479 downto 0);
    signal mpp         : std_logic_vector(1 downto 0);
    signal prv         : std_logic_vector(1 downto 0);

    -- === Helper functions ===
    -- Natural to vector
    function u(
        v : natural;
        w : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_unsigned(v, w));
    end function;

    -- Integer to vector
    function s(
        v : integer;
        w : natural) return std_logic_vector is
    begin
        return std_logic_vector(to_signed(v, w));
    end function;

    -- Address as hex text
    function hex(v : std_logic_vector) return string is
        constant DIGITS : string(1 to 16) := "0123456789ABCDEF";
        variable n : unsigned(31 downto 0) := resize(unsigned(v), 32);
        variable t : string(1 to 5);
    begin
        for i in t'range loop
            t(i) := DIGITS(to_integer(n(23 - 4*i downto 20 - 4*i)) + 1);
        end loop;
        return "0x" & t;
    end function;

    -- PMP rules: the lowest-numbered entry that covers the word decides
    function allowed(
        cfg   : std_logic_vector(127 downto 0);
        addrs : std_logic_vector(479 downto 0);
        a     : word_t;
        m     : boolean;
        r     : std_logic;
        w     : std_logic;
        x     : std_logic) return boolean is
        variable word  : unsigned(34 downto 0);
        variable first : unsigned(34 downto 0);
        variable size  : unsigned(34 downto 0);
        variable below : unsigned(34 downto 0) := (others => '0');
        variable top   : unsigned(34 downto 0);
        variable c     : byte_t;
        variable p     : std_logic_vector(29 downto 0);
    begin
        word := "000" & unsigned(a(31 downto 2)) & "00";
        for i in 0 to 15 loop
            c     := cfg(8*i+7 downto 8*i);
            p     := addrs(30*i+29 downto 30*i);
            top   := "000" & unsigned(p) & "00";
            first := top;
            size  := (others => '0');
            case c(4 downto 3) is
                when "01" =>
                    first := below;
                    if top > below then
                        size := top - below;
                    end if;
                when "10" =>
                    size := to_unsigned(4, 35);
                when "11" =>
                    size := to_unsigned(8, 35);
                    for b in p'reverse_range loop
                        exit when p(b) = '0';
                        first(b + 2) := '0';
                        size := shift_left(size, 1);
                    end loop;
                when others => null;
            end case;
            if word >= first and word < first + size then
                return (m and c(7) = '0') or
                       ((r = '0' or c(0) = '1') and (w = '0' or c(1) = '1') and (x = '0' or c(2) = '1'));
            end if;
            below := top;
        end loop;
        return m;
    end function;

    -- True inside the program buffer or the debug entry page
    function of_debugger(a : word_t) return boolean is
        variable n : natural;
    begin
        n := to_integer(unsigned(a(30 downto 0)));
        return a(31) = '0' and ((n >= BUFFER_AT and n < BUFFER_END) or (n >= DEBUG_AT and n < DEBUG_END));
    end function;

    -- True inside the memory of the debugger
    function in_area(a : word_t) return boolean is
    begin
        return unsigned(a) >= AREA_AT and unsigned(a) < DEBUG_END;
    end function;
begin
    -- === Clock and bus ===
    -- Clock and the other bus masters
    clk <= not clk after 5 ns when not stopped;
    req(N-1 downto 1)      <= other_req;
    addr(AW*N-1 downto AW) <= other_addr;
    s_stall <= '1' when stall_n > 0 else '0';

    -- Tile under test
    tile: entity work.hart_tile
        generic map (
            SH_AW            => AW,
            ENABLE_IF_AHEAD  => IF_AHEAD,
            ENABLE_ZIHINT    => true,
            ENABLE_TRAPCSR   => true,
            ENABLE_ZICBOZ    => true,
            ENABLE_ZCMP      => true,
            ENABLE_UMODE     => true,
            ENABLE_PMP       => true,
            ENABLE_DEBUG     => true,
            DEBUG_ENTRY_ADDR => u(DEBUG_AT, 32)
        )
        port map (
            clk           => clk,
            resetn        => resetn,
            hart_id       => x"00000000",
            msip_in       => line(0),
            mtip_in       => line(1),
            meip_in       => line(2),
            dbg_haltreq   => haltreq,
            dbg_halted    => halted,
            flash_mem_en  => open,
            flash_clk_mem => open,
            flash_mab     => open,
            sh_req        => req(0),
            sh_we         => we(3 downto 0),
            sh_addr       => addr(AW-1 downto 0),
            sh_wdata      => wdata(31 downto 0),
            sh_gnt        => gnt(0),
            sh_done       => done(0),
            sh_rdata      => rdata,
            sh_lrsc       => lrsc(1 downto 0),
            sh_scfail     => scfail(0),
            sh_resv_valid => resv(0),
            sh_lock       => lock(0),
            tcm_ext_rdata => open,
            tcm_ext_done  => open,
            trap_flag     => open,
            a0            => open
        );

    -- Shares the bus between the tile and the other masters
    arbiter: entity work.mp_arbiter
        generic map (
            N          => N,
            ADDR_WIDTH => AW,
            DATA_WIDTH => 32,
            MW         => 2
        )
        port map (
            clk      => clk,
            resetn   => resetn,
            req      => req,
            we       => we,
            addr     => addr,
            wdata    => wdata,
            lock     => lock,
            gnt      => gnt,
            done     => done,
            rdata    => rdata,
            s_en     => s_en,
            s_stall  => s_stall,
            s_master => s_owner,
            s_we     => s_we,
            s_addr   => s_addr,
            s_wdata  => s_wdata,
            s_rdata  => s_rdata
        );

    -- Reservations for load-reserved and store-conditional
    reservations: entity work.resv_unit
        generic map (
            N          => N,
            ADDR_WIDTH => AW
        )
        port map (
            clk          => clk,
            resetn       => resetn,
            lr_sc        => lrsc,
            gnt          => gnt,
            s_en         => s_en,
            s_we         => s_we,
            s_addr       => s_addr,
            s_we_gated   => s_we_ok,
            sc_fail      => scfail,
            resv_valid_o => resv
        );

    -- === Memory and requests ===
    -- Program, data and bench registers, interrupts and halts
    memory: process
        variable ram     : words_t(0 to 63) := (others => x"00000000");
        variable a       : natural;
        variable s1      : positive := SEED;
        variable s2      : positive := 7;
        variable busy    : boolean := false;
        variable halt_pc : word_t := (others => '0');
        -- Debugger accesses in this halt; late ones are harmless
        variable peeks   : natural := 0;
        -- Where some PMP entry begins or ends
        variable edge    : natural := TCM;

        -- Random integer in a range
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- One in k chance of a set bit
        impure function one_in(k : positive) return std_logic is
        begin
            if rnd(1, k) = 1 then
                return '1';
            end if;
            return '0';
        end function;

        -- Random setting: low entries cover the debugger, the next ones guard the handlers
        impure function rnd_cfg(i : natural) return byte_t is
            variable x : byte_t;
        begin
            if i >= ENTRIES then
                return x"00";
            end if;
            if i < 3 then
                x := one_in(3) & "00" & u(rnd(0, 3), 2) & one_in(4) & u(rnd(0, 3), 2);
                if i = 0 and x(4 downto 3) = "01" then
                    -- A range from 0 would cover the trap handler
                    x(4 downto 3) := "10";
                end if;
                return x;
            end if;
            if i < 6 then
                x := x"18";
                if locked then
                    x := x or x"87";
                end if;
                return x;
            end if;
            if i = ENTRIES - 1 and rnd(0, 2) > 0 then
                -- The rest of the memory is open
                return x"1F";
            end if;
            if rnd(0, 1) = 0 then
                return x"00";
            end if;
            x := u(rnd(0, 255), 8) and x"1F";
            if i > 6 then
                x(7) := one_in(8);
            end if;
            -- Executable more often than not
            x(2) := x(2) or x(0);
            return x;
        end function;

        -- Random address for a PMP entry, often at the edge of a region
        impure function rnd_addr(i : natural) return natural is
            variable w : natural;
            variable n : natural;
        begin
            case i is
                when 0 to 2 =>
                    case rnd(0, 4) is
                        when 0      => w := BUFFER_AT / 4 + rnd(-2, 2);
                        when 1      => w := BUFFER_END / 4 + rnd(-2, 2);
                        when 2      => w := DEBUG_AT / 4 + rnd(-2, 2);
                        when 3      => w := DEBUG_END / 4 + rnd(-2, 2);
                        when others => w := rnd(BUFFER_AT / 4, DEBUG_END / 4);
                    end case;
                    n := rnd(0, 14);
                    if n > 7 then
                        return w;
                    end if;
                    return (w / 2 ** (n + 1)) * 2 ** (n + 1) + 2 ** n - 1;
                when 3 => return 16#FF#;
                when 4 => return 16#20FF#;
                when 5 => return 16#40FF#;
                when ENTRIES - 1 =>
                    return 2 ** 30 - 1;
                when others =>
                    w := (FIELD_AT + rnd(0, FIELD_LEN + 8)) / 4;
                    w := (DATA_AT + rnd(0, 255)) / 4 when rnd(0, 7) = 0;
                    w := w + TCM / 4 when rnd(0, 1) = 1;
                    if rnd(0, 1) = 0 then
                        edge := 4 * w;
                    end if;
                    n := rnd(0, 14);
                    if n > 8 then
                        return w;
                    end if;
                    return (w / 2 ** (n + 1)) * 2 ** (n + 1) + 2 ** n - 1;
            end case;
        end function;

        -- Random address to return to, often near an edge
        impure function rnd_pc return natural is
            variable from : natural := edge - rnd(0, 12);
        begin
            if rnd(0, 3) = 0 then
                return borders(rnd(0, n_borders - 1));
            end if;
            if rnd(0, 3) > 0 then
                for i in 0 to n_starts - 1 loop
                    if starts(i) >= from mod TCM and from mod TCM >= FIELD_AT then
                        return starts(i) + from - from mod TCM;
                    end if;
                end loop;
            end if;
            return starts(rnd(0, n_starts - 1)) + TCM * rnd(0, 1);
        end function;
    begin
        wait until rising_edge(clk);
        if resetn = '0' then
            started <= '0';
            visited <= 0;
            stall_n <= 0;
            line    <= "000";
            haltreq <= '0';
            busy    := false;
        else
            -- Random bus stalls
            if (s_en = '1' or busy) and stall_n > 0 then
                busy    := true;
                stall_n <= stall_n - 1;
            elsif s_en = '1' or busy then
                busy := false;
                if load > 0 and rnd(0, 3) < load then
                    stall_n <= rnd(0, 4 * load);
                end if;
            end if;

            -- Random interrupts and halt requests
            for i in line'range loop
                if started = '1' and rnd(0, 150) = 0 then
                    line(i) <= '1';
                end if;
            end loop;
            if halted = '0' then
                peeks := 0;
            end if;
            if halted = '1' then
                haltreq <= '0';
            elsif started = '1' and rnd(0, 300) = 0 then
                haltreq <= '1';
            end if;
        end if;

        -- Accesses from the tile
        if s_en = '1' and s_owner = "00" then
            a := to_integer(unsigned(s_addr)) * 4;
            if a < 16#1000# then
                s_rdata <= image(a / 2 + 1) & image(a / 2);
            elsif a < IO then
                s_rdata <= ram(a / 4 mod 64);
            elsif a >= IO + R_CFG and a < IO + R_CFG + 16 then
                for b in 0 to 3 loop
                    s_rdata(8*b+7 downto 8*b) <= rnd_cfg((a - IO - R_CFG) mod 16 + b);
                end loop;
            elsif a >= IO + R_ADDR and a < IO + R_ADDR + 64 then
                s_rdata <= u(rnd_addr((a - IO - R_ADDR) / 4), 32);
            elsif a = IO + R_LOCK then
                s_rdata <= rnd_cfg(7) & x"98" & rnd_cfg(5) & rnd_cfg(4);
            elsif a = IO + R_PEEK then
                case rnd(0, 7) is
                    when 0 | 1  => s_rdata <= u(AREA_AT + 4 * rnd(-2, 3), 32);
                    when 2      => s_rdata <= u(DEBUG_END + 4 * rnd(-2, 3), 32);
                    when 3 | 4  => s_rdata <= u(4 * rnd(AREA_AT / 4, DEBUG_END / 4 - 1), 32);
                    when others => s_rdata <= u(IO + 16#200#, 32);
                end case;
                peeks := peeks + 1;
                if peeks > 12 then
                    s_rdata <= u(IO + 16#200#, 32);
                end if;
            elsif a = IO + R_LEAP then
                s_rdata <= u(BUFFER_END - 4, 32);
                case rnd(0, 7) is
                    when 0      => s_rdata <= u(BUFFER_AT - 4, 32);
                    when 1      => s_rdata <= u(BUFFER_END, 32);
                    when 2      => s_rdata <= u(DEBUG_AT - 4, 32);
                    when 3      =>
                        if image(DEBUG_END / 2) = x"0001" then
                            s_rdata <= u(DEBUG_END, 32);
                        end if;
                    when others => null;
                end case;
            elsif a = IO + R_MEPC then
                s_rdata <= u(rnd_pc, 32);
            elsif a = IO + R_MSTATUS then
                s_rdata <= (
                    17      => one_in(4),
                    12 | 11 => one_in(3),
                    7       => not one_in(4),
                    others  => '0'
                );
            elsif a = IO + R_POINTER then
                s_rdata <= u(DATA_AT + 4 * rnd(0, 63) + rnd(0, 1) * (TCM - 16#C00#), 32);
                if rnd(0, 1) = 0 then
                    s_rdata <= u(4 * rnd(AREA_AT / 4 - 1, DEBUG_END / 4), 32);
                end if;
            elsif a = IO + R_DCSR then
                s_rdata <= (
                    15 | 12 => one_in(2),
                    2       => one_in(4),
                    1 | 0   => one_in(2),
                    others  => '0'
                );
                if NO_DRETM then
                    s_rdata(1 downto 0) <= "00";
                end if;
            elsif a = IO + R_DPC then
                s_rdata <= halt_pc when rnd(0, 1) = 0 else u(rnd_pc, 32);
            else
                s_rdata <= (others => '0');
            end if;

            if s_we_ok /= "0000" then
                if a >= DATA_AT and a < IO then
                    ram(a / 4 mod 64) := s_wdata;
                elsif a = IO + R_DPC then
                    halt_pc := s_wdata;
                elsif a = IO + R_CAUSE then
                    line    <= "000";
                    visited <= visited + 1;
                elsif a = IO + R_START then
                    started <= '1';
                end if;
            end if;
        end if;

        -- Random requests from the other masters
        for m in 1 to N-1 loop
            if resetn = '0' or done(m) = '1' then
                other_req(m) <= '0';
            elsif other_req(m) = '0' and rnd(0, 40) < load * load then
                other_req(m) <= '1';
                other_addr(AW*(m+1)-1 downto AW*m) <= u(16#6000# + rnd(0, 255), AW);
            end if;
        end loop;
    end process;

    -- === Monitors ===
    -- Signals inside the core
    core_resetn <= << signal .tile_pmp_tb.tile.resetn_core : std_logic >>;
    core_en     <= << signal .tile_pmp_tb.tile.core.en_clk_cpu : std_logic >>;
    dispatch    <= << signal .tile_pmp_tb.tile.core.dec_dispatch : std_logic >>;
    half_fetch  <= << signal .tile_pmp_tb.tile.core.repeat_if_req : std_logic >>;
    refused     <= << signal .tile_pmp_tb.tile.core.pmp_if_squash : std_logic >>;
    refused_at  <= << signal .tile_pmp_tb.tile.core.pmp_f_addr_r : word_t >>;
    in_trap     <= << signal .tile_pmp_tb.tile.core.mtrap_sv_lvl : std_logic >>;
    in_vector   <= << signal .tile_pmp_tb.tile.core.trap_entry_seq : std_logic >>;
    in_mret     <= << signal .tile_pmp_tb.tile.core.mtrap_ret_lvl : std_logic >>;
    in_halt     <= << signal .tile_pmp_tb.tile.core.dbg_sv_lvl : std_logic >>;
    in_dret     <= << signal .tile_pmp_tb.tile.core.dbg_ret_lvl : std_logic >>;
    debugging   <= << signal .tile_pmp_tb.tile.core.debug_mode : std_logic >>;
    priv_m      <= << signal .tile_pmp_tb.tile.core.trap_priv_mode : std_logic >>;
    pc          <= << signal .tile_pmp_tb.tile.core.pc : word_t >>;
    bus_addr    <= << signal .tile_pmp_tb.tile.core.data_addr : word_t >>;
    word32      <= << signal .tile_pmp_tb.tile.core.instr_curr : word_t >>;
    word16      <= << signal .tile_pmp_tb.tile.core.instr_to_decomp : word_t >>;
    memory_op   <= << signal .tile_pmp_tb.tile.core.mem_access_instr : std_logic >>;
    data_op     <= << signal .tile_pmp_tb.tile.core.pmp_d_active : std_logic >>;
    data_deny   <= << signal .tile_pmp_tb.tile.core.pmp_d_deny : std_logic >>;
    data_at_v   <= << signal .tile_pmp_tb.tile.core.pmp_d_addr : word_t >>;
    data_rd     <= << signal .tile_pmp_tb.tile.core.pmp_d_rd : std_logic >>;
    data_wr     <= << signal .tile_pmp_tb.tile.core.pmp_d_wr : std_logic >>;
    cfg         <= << signal .tile_pmp_tb.tile.core.pmp_cfg_flat_sig : std_logic_vector(127 downto 0) >>;
    addrs       <= << signal .tile_pmp_tb.tile.core.pmp_addr_flat_sig : std_logic_vector(479 downto 0) >>;
    mpp         <= << signal .tile_pmp_tb.tile.core.csr_unit_inst.mst_mpp : std_logic_vector(1 downto 0) >>;
    mprv        <= << signal .tile_pmp_tb.tile.core.csr_unit_inst.mst_mprv : std_logic >>;
    prv         <= << signal .tile_pmp_tb.tile.core.csr_unit_inst.dcsr_prv_r : std_logic_vector(1 downto 0) >>;

    -- A bus request must hold still until it is released
    hold: process
        variable was   : std_logic := '0';
        variable old   : std_logic_vector(AW + 5 downto 0);
        variable now_v : std_logic_vector(AW + 5 downto 0);
    begin
        wait until rising_edge(clk);
        now_v := addr(AW-1 downto 0) & we(3 downto 0) & lrsc(1 downto 0);
        if was = '1' and req(0) = '1' and resetn = '1' and now_v /= old then
            report "CHECK FAILED: the request moved from " & hex(old(AW + 5 downto 6) & "00") &
                   " to " & hex(now_v(AW + 5 downto 6) & "00") severity warning;
            bus_fails <= bus_fails + 1;
        end if;
        was := req(0);
        old := now_v;
    end process;

    -- Checks each fetch and data access against the PMP model
    monitor: process

        -- Privilege and debug mode in the model, now and after a return
        variable m      : boolean := true;
        variable next_m : boolean := true;
        variable wide   : boolean := true;
        variable d      : boolean := false;
        variable next_d : boolean := false;
        -- Debugger code: run against the PMP, and refused to others
        variable exempted : natural := 0;
        variable barred   : natural := 0;
        -- Debugger data: passed against the PMP, refused to its other code and to others
        variable freed    : natural := 0;
        variable held     : natural := 0;
        variable kept_out : natural := 0;
        variable plain    : boolean;
        variable legal    : boolean;
        -- First clock of a state
        variable first_clk : boolean := true;
        variable last      : event_t := BOOT;
        variable seen      : counts_t := (others => 0);
        variable ran_m     : natural := 0;
        variable ran_u     : natural := 0;
        variable denied    : natural := 0;
        variable second    : word_t;
        variable target    : word_t;
        variable low       : half_t;
        variable high      : half_t;
        variable fails     : natural := 0;

        -- Counts and reports a failed check
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                fails := fails + 1;
                model_fails <= fails;
                report "CHECK FAILED: " & msg & ", pc " & hex(pc) & ", bus " & hex(bus_addr) &
                       ", M-mode " & boolean'image(m) & ", debug " & boolean'image(d) & ", after " &
                       event_t'image(last) & " at " & time'image(now)
                       severity warning;
            end if;
        end procedure;

        -- True if the word may run with this privilege
        impure function runs(
            a    : word_t;
            as_m : boolean;
            as_d : boolean) return boolean is
        begin
            return (as_d and of_debugger(a)) or allowed(cfg, addrs, a, as_m, '0', '0', '1');
        end function;
    begin
        wait until rising_edge(clk) or stopped;
        if stopped then
            report "ran " & integer'image(ran_m) & " in M-mode, " & integer'image(ran_u) & " in U-mode, " &
                   integer'image(denied) & " fetches refused";
            report integer'image(exempted) & " words of the debugger ran against the PMP, " & integer'image(barred) &
                   " were refused to others";
            report integer'image(freed) & " data accesses of the debugger passed against the PMP, " &
                   integer'image(held) & " by its other instructions were refused, " & integer'image(kept_out) &
                   " of others";
            if exempted = 0 or barred = 0 or freed = 0 or held = 0 or kept_out = 0 then
                report "CHECK FAILED: never happened" severity warning;
                fails := fails + 1;
            end if;

            -- Every kind of change must have happened
            for e in event_t loop
                report event_t'image(e) & " " & integer'image(seen(e));
                if seen(e) = 0 then
                    report "CHECK FAILED: never happened" severity warning;
                    fails := fails + 1;
                end if;
            end loop;
            model_fails <= fails;
            wait;
        end if;

        if core_resetn = '0' then
            m := true;
            d := false;
            last := BOOT;
            seen(BOOT) := seen(BOOT) + 1;
            first_clk := true;
        else
            -- Check each bus access; a trap entry fetches one word that is never run
            if first_clk then
                next_m := m;
                next_d := (d or in_halt = '1') and in_dret = '0';
                if in_mret = '1' then
                    next_m := mpp = "11";
                elsif in_dret = '1' then
                    next_m := prv = "11";
                elsif in_halt = '1' or (in_vector = '1' and in_trap = '0') then
                    next_m := true;
                end if;
            end if;
            if in_mret = '1' or in_dret = '1' or in_halt = '1' or in_vector = '1' or
               ((dispatch = '1' or half_fetch = '1' or refused = '1') and memory_op = '0' and data_op = '0') then
                ok(bus_addr = x"00000000" or runs(bus_addr, next_m, next_d), "a forbidden fetch was issued");
            end if;
            first_clk := core_en = '1';

            -- Check what the core runs or refuses
            if core_en = '1' then
                low    := image(to_integer(unsigned(pc(11 downto 1))));
                high   := image(to_integer(unsigned(pc(11 downto 1))) + 1);
                second := std_logic_vector(unsigned(pc) + 2);
                wide   := low(1 downto 0) = "11";
                if dispatch = '1' then
                    ok((priv_m = '1') = m, "wrong privilege");
                    ok((debugging = '1') = d, "wrong debug mode");
                    ok(runs(pc, m, d) and (not wide or runs(second, m, d)), "a forbidden instruction ran");
                    exempted := exempted + 1 when not runs(pc, m, false);
                    ok((wide and word32 = high & low) or (not wide and word16(15 downto 0) = low),
                       "wrong instruction " & hex(word32));
                    ok(m or mprv = '0', "MPRV set in U-mode");
                    ran_m := ran_m + 1 when m;
                    ran_u := ran_u + 1 when not m;
                end if;
                if refused = '1' then
                    target := pc when refused_at(31 downto 2) = pc(31 downto 2) else second;
                    ok(refused_at(31 downto 2) = target(31 downto 2) and not runs(target, m, d),
                       "a legal fetch was refused");
                    barred := barred + 1 when of_debugger(target);
                    denied := denied + 1;
                end if;
                if data_op = '1' then
                    plain := low(6 downto 0) = "0000011" or low(6 downto 0) = "0100011" or
                             (low(1 downto 0) = "00" and (low(15 downto 13) = "010" or low(15 downto 13) = "110"));
                    legal := allowed(
                        cfg,
                        addrs,
                        data_at_v,
                        d or (m and mprv = '0') or (mprv = '1' and mpp = "11"),
                        data_rd,
                        data_wr,
                        '0');
                    ok((data_deny = '0') = (legal or (d and plain and in_area(data_at_v))),
                       "wrong check of a data access");
                    if in_area(data_at_v) and not legal then
                        freed    := freed + 1 when d and plain;
                        held     := held + 1 when d and not plain;
                        kept_out := kept_out + 1 when not d;
                    end if;
                end if;

                -- Follow the change of privilege
                m := next_m;
                d := next_d;
                if in_trap = '1' then
                    m := true;
                    last := TRAP_ENTRY;
                elsif in_halt = '1' then
                    last := DEBUG_ENTRY;
                elsif in_mret = '1' then
                    last := MRET_M when m else MRET_U;
                elsif in_dret = '1' then
                    last := DRET_M when m else DRET_U;
                end if;
                if in_trap = '1' or in_halt = '1' or in_mret = '1' or in_dret = '1' then
                    seen(last) := seen(last) + 1;
                end if;
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- Writes random programs and runs them
    main: process
        variable s1   : positive := SEED;
        variable s2   : positive := 90001;
        variable code : image_t;
        variable pc   : natural;
        variable n    : natural;
        variable k    : natural;
        variable gap  : natural range 0 to 1;
        -- Kind of the next debugger access
        variable kind  : natural := SEED;
        variable stuck : natural := 0;

        -- Random integer in a range
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- === Assembler ===
        -- Append one instruction
        procedure op16(i : half_t) is
        begin
            code(pc / 2) := i;
            pc := pc + 2;
        end procedure;
        procedure op32(i : word_t) is
        begin
            op16(i(15 downto 0));
            op16(i(31 downto 16));
        end procedure;

        -- Common instructions
        procedure itype(
            imm    : integer;
            rs1    : integer;
            f3     : integer;
            rd     : integer;
            opcode : natural := 16#13#) is
        begin
            op32(s(imm, 12) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(opcode, 7));
        end procedure;
        procedure lw(
            rd  : integer;
            rs1 : integer;
            imm : integer) is
        begin
            itype(imm, rs1, 2, rd, 16#03#);
        end procedure;
        procedure sw(
            rs2 : integer;
            rs1 : integer;
            imm : integer) is
            variable i : std_logic_vector(11 downto 0);
        begin
            i := s(imm, 12);
            op32(i(11 downto 5) & u(rs2, 5) & u(rs1, 5) & "010" & i(4 downto 0) & u(16#23#, 7));
        end procedure;
        procedure branch(
            f3     : natural;
            rs1    : natural;
            rs2    : natural;
            target : integer) is
            variable i : std_logic_vector(12 downto 0);
        begin
            i := s(target - pc, 13);
            op32(i(12) & i(10 downto 5) & u(rs2, 5) & u(rs1, 5) & u(f3, 3) & i(4 downto 1) & i(11) & u(16#63#, 7));
        end procedure;

        -- CSR write and read
        procedure csrw(
            csr : natural;
            rs1 : natural) is
        begin
            op32(u(csr, 12) & u(rs1, 5) & "001" & "00000" & u(16#73#, 7));
        end procedure;
        procedure csrr(
            rd  : natural;
            csr : natural) is
        begin
            op32(u(csr, 12) & "00000" & "010" & u(rd, 5) & u(16#73#, 7));
        end procedure;

        -- Load a full word
        procedure li(
            rd : natural;
            v  : natural) is
        begin
            op32(u((v + 16#800#) / 16#1000#, 20) & u(rd, 5) & u(16#37#, 7));
            itype(to_integer(signed(u(v mod 16#1000#, 12))), rd, 0, rd);
        end procedure;
        procedure jump(target : natural) is
            variable i : std_logic_vector(20 downto 0);
        begin
            i := s(target - pc, 21);
            op32(i(20) & i(10 downto 1) & i(11) & i(19 downto 12) & "00000" & u(16#6F#, 7));
        end procedure;

        -- Adds an address to the list of border instructions
        procedure border(a : natural) is
        begin
            borders(k) <= a;
            k := k + 1;
        end procedure;
        -- Debugger access at the address in x30, of each kind in turn
        procedure touch is
            constant ALT : natural := rnd(0, 1);
        begin
            kind := kind + 1;
            case kind mod 12 is
                -- Loads
                when 0 | 1  => itype(0, 30, 2, 31, 16#03#);
                when 2      => itype(2 * rnd(0, 1), 30, 1, 31, 16#03#);
                when 3      => itype(rnd(0, 3), 30, 4, 31, 16#03#);
                -- Stores
                when 4 | 5  => sw(31, 30, 0);
                when 6      => op32("0000000" & u(31, 5) & u(30, 5) & "000" & u(rnd(0, 3), 5) & u(16#23#, 7));
                -- lr.w and sc.w
                when 7      => op32("0001000" & "00000" & u(30, 5) & "010" & u(31, 5) & u(16#2F#, 7));
                when 8      => op32("0001100" & u(31, 5) & u(30, 5) & "010" & u(31, 5) & u(16#2F#, 7));
                -- amoadd.w or amoswap.w
                when 9      => itype(0, 30 * ALT, 0, 31);
                               op32("0000" & u(ALT, 1) & "00" & u(31, 5) & u(30, 5) & "010" & u(31, 5) &
                                    u(16#2F#, 7));
                -- cbo.zero
                when 10     => itype(4, 30, 2, 0, 16#0F#);
                when others =>
                    -- cm.push or cm.pop
                    itype(0, 30, 0, 2);
                    op16("101110" & u(ALT, 1) & "0" & u(rnd(4, 6), 4) & "0010");
                    op16(x"0001");
            end case;
        end procedure;

        -- Loads a CSR from a bench register
        procedure load_csr(
            csr : natural;
            reg : natural;
            tmp : natural) is
        begin
            lw(tmp, 27, reg);
            csrw(csr, tmp);
        end procedure;

        -- Program: start code, debug handler, trap handler and field
        -- x10-x15 work, x16 x17 data, x18 x19 PMP values for the field
        -- x27 bench registers, x28 x29 trap handler, x30 x31 debug handler
        procedure program is
            variable loop_at : natural;
        begin
            code := (others => x"0001");
            pc := 0;
            li(16, DATA_AT);
            li(17, 16#9400#);
            li(27, IO);
            for r in 10 to 19 loop
                if r < 16 or r > 17 then
                    itype(rnd(0, 2047) * boolean'pos(r < 16), 0, 0, r);
                end if;
            end loop;

            -- Copy the handler and the field to the TCM
            for part in 0 to 1 loop
                li(20, HANDLER_AT + part * (FIELD_AT - HANDLER_AT));
                li(21, TCM + HANDLER_AT + part * (FIELD_AT - HANDLER_AT));
                li(22, TCM + HANDLER_AT + part * (FIELD_AT - HANDLER_AT) + FIELD_LEN);
                loop_at := pc;
                lw(23, 20, 0);
                sw(23, 21, 0);
                itype(4, 20, 0, 20);
                itype(4, 21, 0, 21);
                branch(6, 21, 22, loop_at);
            end loop;

            -- Set up traps and interrupts
            -- Standard traps, their handler and the enabled lines
            csrw(16#7C0#, 0);
            li(20, HANDLER_AT + TCM * rnd(0, 1));
            csrw(16#305#, 20);
            li(20, 16#888#);
            csrw(16#304#, 20);
            -- First return address: an ecall
            li(24, FIELD_AT + FIELD_LEN - 8);
            csrw(16#341#, 24);
            sw(0, 27, R_START);
            op32(x"00000073");
            assert pc <= HANDLER_AT severity failure;

            -- Debug handler; with gap set, foreign code touches its first and last word
            k   := 0;
            gap := rnd(0, 1);
            for i in 0 to 2 loop
                border(BUFFER_AT - 8 + 2 * i);
                border(BUFFER_END + 2 * i);
                border(DEBUG_AT - 6 + 2 * i);
            end loop;
            border(BUFFER_AT - 2);
            border(BUFFER_AT + 4 * gap);
            border(BUFFER_AT + 4 * gap + 4);
            border(BUFFER_END - 4);
            border(DEBUG_AT);
            border(DEBUG_AT + 4);
            border(DEBUG_AT + 16#80#);
            border(DEBUG_END - 4 - 4 * gap);
            border(DEBUG_END - 4 + 2 * gap);
            border(DEBUG_END + 2);
            if gap = 1 then
                pc := BUFFER_AT - 2;
                itype(rnd(0, 2047), 10, 0, 10);
                pc := DEBUG_END - 2;
                itype(rnd(0, 2047), 10, 0, 10);
            else
                border(DEBUG_END);
            end if;
            n_borders <= k;
            -- Stop whoever runs on behind the code
            for a in 0 to 1 loop
                pc := BUFFER_END + 16#10# + a * (DEBUG_END - BUFFER_END);
                op32(x"00000073");
            end loop;
            pc := DEBUG_AT;
            csrr(31, 16#7B1#);
            sw(31, 27, R_DPC);
            for i in 1 to 4 loop
                lw(30, 27, R_PEEK);
                touch;
            end loop;
            jump(BUFFER_AT + 4 * gap);
            pc := BUFFER_AT + 4 * gap;
            load_csr(16#7B1#, R_DPC, 31);
            lw(30, 27, R_PEEK);
            lw(30, 30, 0);
            lw(30, 27, R_LEAP);
            itype(0, 30, 0, 0, 16#67#);
            pc := BUFFER_END - 4;
            jump(DEBUG_AT + 16#7C#);
            pc := DEBUG_AT + 16#7C#;
            load_csr(16#7B0#, R_DCSR, 31);
            jump(DEBUG_END - 4 - 4 * gap);
            pc := DEBUG_END - 4 - 4 * gap;
            -- dret
            op32(x"7B200073");

            -- Trap handler: draw new settings and return somewhere random
            pc := HANDLER_AT;
            -- A stray mret must not lead into the middle of this handler
            csrw(16#341#, 24);
            csrr(29, 16#342#);
            sw(29, 27, R_CAUSE);
            for i in 0 to ENTRIES - 1 loop
                load_csr(16#3B0# + i, R_ADDR + 4 * i, 28);
            end loop;
            load_csr(16#3A0#, R_CFG, 28);
            -- Read these before more entries can lock, because the field may run next
            lw(18, 27, R_LOCK);
            lw(19, 27, R_ADDR + 4 * 6);
            load_csr(16#3A1#, R_CFG + 4, 28);
            load_csr(16#3A2#, R_CFG + 8, 28);
            load_csr(16#341#, R_MEPC, 28);
            lw(29, 27, R_POINTER);
            load_csr(16#300#, R_MSTATUS, 28);
            -- MPRV decides whose access this is
            lw(28, 29, 0);
            -- mret
            op32(x"30200073");
            assert pc <= HANDLER_AT + FIELD_LEN severity failure;

            -- Field of random instructions
            pc := FIELD_AT;
            n  := 0;
            while pc < FIELD_AT + FIELD_LEN - 24 loop
                starts(n) <= pc;
                n := n + 1;
                case rnd(0, 23) is
                    -- c.addi and addi
                    when 0 to 8   => op16("000" & "0" & u(rnd(10, 15), 5) & u(rnd(0, 31), 5) & "01");
                    when 9 to 13  => itype(rnd(0, 2047), rnd(10, 15), 0, rnd(10, 15));
                    when 14 | 15  => lw(rnd(10, 15), rnd(16, 17), 4 * rnd(0, 63));
                    when 16       => sw(rnd(10, 15), rnd(16, 17), 4 * rnd(0, 63));
                    when 17       => branch(rnd(4, 7), rnd(10, 15), rnd(10, 15), pc + 4);
                    -- ecall, ebreak, fence and mret
                    when 18       => op32(x"00000073");
                    when 19       => op32(x"00100073");
                    when 20       => op32(x"0000000F");
                    when 21       => op32(x"30200073");
                    -- PMP writes
                    when 22       => csrw(16#3A1#, 18);
                    when others   => csrw(16#3B6#, 19);
                end case;
            end loop;
            for i in 0 to 5 loop
                op32(x"00000073");
            end loop;
        end procedure;
    begin
        -- === Runs ===
        for run in 1 to RUNS loop
            resetn <= '0';
            program;
            image    <= code;
            n_starts <= n;
            locked   <= rnd(0, 2) = 0;
            load     <= rnd(0, 3);
            for i in 1 to 4 loop
                wait until rising_edge(clk);
            end loop;
            resetn <= '1';
            wait until visited >= VISITS for VISITS * 400 us;
            if visited < VISITS then
                stuck := stuck + 1;
                report "CHECK FAILED: run " & integer'image(run) & " stops after " & integer'image(visited) & " traps"
                    severity warning;
            end if;
            exit when stuck + bus_fails + model_fails > 20;
        end loop;
        stopped <= true;
        wait for 1 ns;
        report "tile_pmp_tb: seed " & integer'image(SEED) & ", " & integer'image(stuck + bus_fails + model_fails) &
               " failed";
        if stuck + bus_fails + model_fails = 0 then
            report "ALL CHECKS PASSED";
        end if;
        wait;
    end process;
end architecture;
