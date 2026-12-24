-- VestaRV: PMP and privilege checks on a tile behind the shared-memory arbiter
-- Runs random programs, PMP settings, traps, debug halts and bus stalls
-- A model of the privileged specification judges every fetch and data access
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.periph_tb_pkg.all;
use work.prog_tb_pkg.all;

entity tile_pmp_tb is
    generic (
        SEED     : positive := 1;
        IF_AHEAD : boolean  := true;
        -- Resets, each with a new program, and trap handler visits in each
        -- Every kind of event must happen, so a short run may fail for want of one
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

    -- Words and address lists
    subtype byte_t is std_logic_vector(7 downto 0);
    type words_t is array (natural range <>) of word_t;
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
    signal image   : image_t(0 to 2047) := (others => NOP16);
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

    -- Counts the checks
    shared variable sb : scoreboard;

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
    -- Address as hex text
    function address(v : std_logic_vector) return string is
    begin
        return "0x" & hex(std_logic_vector(resize(unsigned(v), 20)));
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
    clock_gen(clk, 10 ns);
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
    -- One random draw per statement: simulators differ in the order inside an expression
    memory: process
        variable rand    : random_gen;
        variable ram     : words_t(0 to 63) := (others => x"00000000");
        variable busy    : boolean := false;
        variable halt_pc : word_t := (others => '0');
        -- Debugger accesses in this halt; late ones are harmless
        variable peeks   : natural := 0;
        -- Where some PMP entry begins or ends
        variable edge    : natural := TCM;

        impure function one_in(k : positive) return std_logic is
        begin
            if rand.int(1, k) = 1 then
                return '1';
            end if;
            return '0';
        end function;

        -- Random setting: low entries cover the debugger, the next ones guard the handlers
        impure function rnd_cfg(i : natural) return byte_t is
            variable x : byte_t := x"00";
        begin
            if i >= ENTRIES then
                return x"00";
            end if;
            if i < 3 then
                x(4 downto 3) := u(rand.int(0, 3), 2);
                x(1 downto 0) := u(rand.int(0, 3), 2);
                x(7) := one_in(3);
                x(2) := one_in(4);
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
            if i = ENTRIES - 1 and rand.int(0, 2) > 0 then
                -- The rest of the memory is open
                return x"1F";
            end if;
            if rand.int(0, 1) = 0 then
                return x"00";
            end if;
            x := u(rand.int(0, 255), 8) and x"1F";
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
                    case rand.int(0, 4) is
                        when 0      => w := BUFFER_AT / 4 + rand.int(-2, 2);
                        when 1      => w := BUFFER_END / 4 + rand.int(-2, 2);
                        when 2      => w := DEBUG_AT / 4 + rand.int(-2, 2);
                        when 3      => w := DEBUG_END / 4 + rand.int(-2, 2);
                        when others => w := rand.int(BUFFER_AT / 4, DEBUG_END / 4);
                    end case;
                    n := rand.int(0, 14);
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
                    w := (FIELD_AT + rand.int(0, FIELD_LEN + 8)) / 4;
                    w := (DATA_AT + rand.int(0, 255)) / 4 when rand.int(0, 7) = 0;
                    w := w + TCM / 4 when rand.int(0, 1) = 1;
                    if rand.int(0, 1) = 0 then
                        edge := 4 * w;
                    end if;
                    n := rand.int(0, 14);
                    if n > 8 then
                        return w;
                    end if;
                    return (w / 2 ** (n + 1)) * 2 ** (n + 1) + 2 ** n - 1;
            end case;
        end function;

        -- Random address to return to, often near an edge
        impure function rnd_pc return natural is
            variable from : natural := edge - rand.int(0, 12);
        begin
            if rand.int(0, 3) = 0 then
                return borders(rand.int(0, n_borders - 1));
            end if;
            if rand.int(0, 3) > 0 then
                for i in 0 to n_starts - 1 loop
                    if starts(i) >= from mod TCM and from mod TCM >= FIELD_AT then
                        return starts(i) + from - from mod TCM;
                    end if;
                end loop;
            end if;
            from := starts(rand.int(0, n_starts - 1));
            return from + TCM * rand.int(0, 1);
        end function;

        -- Random interrupts and halt requests
        procedure draw_requests is
        begin
            for i in line'range loop
                if started = '1' and rand.int(0, 150) = 0 then
                    line(i) <= '1';
                end if;
            end loop;
            if halted = '0' then
                peeks := 0;
            end if;
            if halted = '1' then
                haltreq <= '0';
            elsif started = '1' and rand.int(0, 300) = 0 then
                haltreq <= '1';
            end if;
        end procedure;

        -- Read data of the program, the shared data and the bench registers
        procedure read_word(a : natural) is
            variable offset : natural;
        begin
            if a < 16#1000# then
                s_rdata <= fetch(image, a);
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
                case rand.int(0, 7) is
                    when 0 | 1  => s_rdata <= u(AREA_AT + 4 * rand.int(-2, 3), 32);
                    when 2      => s_rdata <= u(DEBUG_END + 4 * rand.int(-2, 3), 32);
                    when 3 | 4  => s_rdata <= u(4 * rand.int(AREA_AT / 4, DEBUG_END / 4 - 1), 32);
                    when others => s_rdata <= u(IO + 16#200#, 32);
                end case;
                peeks := peeks + 1;
                if peeks > 12 then
                    s_rdata <= u(IO + 16#200#, 32);
                end if;
            elsif a = IO + R_LEAP then
                s_rdata <= u(BUFFER_END - 4, 32);
                case rand.int(0, 7) is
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
                s_rdata     <= (others => '0');
                s_rdata(17) <= one_in(4);
                s_rdata(12) <= one_in(3);
                s_rdata(11) <= one_in(3);
                s_rdata(7)  <= not one_in(4);
            elsif a = IO + R_POINTER then
                offset := rand.int(0, 1) * (TCM - 16#C00#);
                s_rdata <= u(DATA_AT + 4 * rand.int(0, 63) + offset, 32);
                if rand.int(0, 1) = 0 then
                    s_rdata <= u(4 * rand.int(AREA_AT / 4 - 1, DEBUG_END / 4), 32);
                end if;
            elsif a = IO + R_DCSR then
                s_rdata     <= (others => '0');
                s_rdata(15) <= one_in(2);
                s_rdata(12) <= one_in(2);
                s_rdata(2)  <= one_in(4);
                s_rdata(1)  <= one_in(2);
                s_rdata(0)  <= one_in(2);
                if NO_DRETM then
                    s_rdata(1 downto 0) <= "00";
                end if;
            elsif a = IO + R_DPC then
                s_rdata <= halt_pc when rand.int(0, 1) = 0 else u(rnd_pc, 32);
            else
                s_rdata <= (others => '0');
            end if;
        end procedure;

        -- Writes to the shared data and the bench registers
        procedure write_word(a : natural) is
        begin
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
        end procedure;

        -- The other masters read now and then
        procedure draw_other_masters is
        begin
            for m in 1 to N-1 loop
                if resetn = '0' or done(m) = '1' then
                    other_req(m) <= '0';
                elsif other_req(m) = '0' and rand.int(0, 40) < load * load then
                    other_req(m) <= '1';
                    other_addr(AW*(m+1)-1 downto AW*m) <= u(16#6000# + rand.int(0, 255), AW);
                end if;
            end loop;
        end procedure;
    begin
        rand.seed(SEED, 7);
        loop
            wait until rising_edge(clk);
            if resetn = '0' then
                started <= '0';
                visited <= 0;
                stall_n <= 0;
                line    <= "000";
                haltreq <= '0';
                busy    := false;
            else
                next_stall(rand, busy, stall_n, s_en, load);
                draw_requests;
            end if;
            if s_en = '1' and s_owner = "00" then
                read_word(to_integer(unsigned(s_addr)) * 4);
                if s_we_ok /= "0000" then
                    write_word(to_integer(unsigned(s_addr)) * 4);
                end if;
            end if;
            draw_other_masters;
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
            sb.check(
                false,
                "the request moved from " & address(old(AW + 5 downto 6) & "00") & " to " &
                    address(now_v(AW + 5 downto 6) & "00"));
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

        -- One check, with the state of the hart if it fails
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if cond then
                sb.check(true, msg);
            else
                sb.check(
                    false,
                    msg & ", pc " & address(pc) & ", bus " & address(bus_addr) & ", M-mode " & boolean'image(m) &
                        ", debug " & boolean'image(d) & ", after " & event_t'image(last) & " at " & time'image(now));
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

        -- Each bus access; a trap entry fetches one word that is never run
        procedure check_fetch is
        begin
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
        end procedure;

        -- An instruction that runs
        procedure check_dispatch is
        begin
            ok(priv_m = to_sl(m), "wrong privilege");
            ok(debugging = to_sl(d), "wrong debug mode");
            ok(runs(pc, m, d) and (not wide or runs(second, m, d)), "a forbidden instruction ran");
            exempted := exempted + 1 when not runs(pc, m, false);
            ok((wide and word32 = high & low) or (not wide and word16(15 downto 0) = low),
               "wrong instruction 0x" & hex(word32));
            ok(m or mprv = '0', "MPRV set in U-mode");
            ran_m := ran_m + 1 when m;
            ran_u := ran_u + 1 when not m;
        end procedure;

        -- A fetch that is refused
        procedure check_refusal is
        begin
            target := pc when refused_at(31 downto 2) = pc(31 downto 2) else second;
            ok(refused_at(31 downto 2) = target(31 downto 2) and not runs(target, m, d),
               "a legal fetch was refused");
            barred := barred + 1 when of_debugger(target);
            denied := denied + 1;
        end procedure;

        -- A data access
        procedure check_data is
        begin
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
            ok(data_deny = to_sl(not (legal or (d and plain and in_area(data_at_v)))),
               "wrong check of a data access");
            if in_area(data_at_v) and not legal then
                freed    := freed + 1 when d and plain;
                held     := held + 1 when d and not plain;
                kept_out := kept_out + 1 when not d;
            end if;
        end procedure;

        -- Follows the change of privilege at the end of a state
        procedure change_mode is
        begin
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
        end procedure;

        -- Prints the counts; each kind of access and of change must have happened
        procedure check_counts is
        begin
            report "ran " & integer'image(ran_m) & " in M-mode, " & integer'image(ran_u) & " in U-mode, " &
                   integer'image(denied) & " fetches refused";
            report integer'image(exempted) & " words of the debugger ran against the PMP, " & integer'image(barred) &
                   " were refused to others";
            report integer'image(freed) & " data accesses of the debugger passed against the PMP, " &
                   integer'image(held) & " by its other instructions were refused, " & integer'image(kept_out) &
                   " of others";
            sb.check(
                exempted > 0 and barred > 0 and freed > 0 and held > 0 and kept_out > 0,
                "a kind of debugger access never happened");
            for e in event_t loop
                report event_t'image(e) & " " & integer'image(seen(e));
                sb.check(seen(e) > 0, event_t'image(e) & " never happened");
            end loop;
        end procedure;
    begin
        wait until rising_edge(clk) or stopped;
        if stopped then
            check_counts;
            wait;
        elsif core_resetn = '0' then
            m := true;
            d := false;
            last := BOOT;
            seen(BOOT) := seen(BOOT) + 1;
            first_clk := true;
        else
            check_fetch;
            if core_en = '1' then
                low    := image(to_integer(unsigned(pc(11 downto 1))));
                high   := image(to_integer(unsigned(pc(11 downto 1))) + 1);
                second := std_logic_vector(unsigned(pc) + 2);
                wide   := low(1 downto 0) = "11";
                if dispatch = '1' then
                    check_dispatch;
                end if;
                if refused = '1' then
                    check_refusal;
                end if;
                if data_op = '1' then
                    check_data;
                end if;
                change_mode;
            end if;
        end if;
    end process;

    -- === Test sequence ===
    -- Writes random programs and runs them
    main: process
        variable rand : random_gen;
        variable code : image_t(image'range);
        -- Byte address of the next instruction
        variable pc   : natural;
        -- Number of border instructions, and whether foreign code touches the debugger's first and last word
        variable k    : natural;
        variable gap  : natural range 0 to 1;
        -- Kind of the next debugger access
        variable kind : natural := SEED;

        -- Adds instructions to the program
        procedure op(i : std_logic_vector) is
        begin
            append(code, pc, i);
        end procedure;

        -- Adds an address to the list of border instructions
        procedure border(a : natural) is
        begin
            borders(k) <= a;
            k := k + 1;
        end procedure;

        -- Debugger access at the address in x30, of each kind in turn
        procedure touch is
            constant ALT : natural := rand.int(0, 1);
        begin
            kind := kind + 1;
            case kind mod 12 is
                -- Loads
                when 0 | 1  => op(lw(31, 30, 0));
                when 2      => op(itype(2 * rand.int(0, 1), 30, 1, 31, 16#03#));
                when 3      => op(itype(rand.int(0, 3), 30, 4, 31, 16#03#));
                -- Stores
                when 4 | 5  => op(sw(31, 30, 0));
                when 6      => op(rtype(0, 31, 30, 0, rand.int(0, 3), 16#23#));
                -- lr.w and sc.w
                when 7      => op(rtype(8, 0, 30, 2, 31, 16#2F#));
                when 8      => op(rtype(12, 31, 30, 2, 31, 16#2F#));
                -- amoadd.w or amoswap.w
                when 9      =>
                    op(addi(31, 30 * ALT, 0));
                    op(rtype(4 * ALT, 31, 30, 2, 31, 16#2F#));
                -- cbo.zero
                when 10     => op(itype(4, 30, 2, 0, 16#0F#));
                -- cm.push or cm.pop
                when others =>
                    op(addi(2, 30, 0));
                    op("101110" & u(ALT, 1) & "0" & u(rand.int(4, 6), 4) & "0010");
                    op(NOP16);
            end case;
        end procedure;

        -- Loads a CSR from a bench register
        procedure load_csr(
            csr : natural;
            reg : natural;
            tmp : natural) is
        begin
            op(lw(tmp, 27, reg));
            op(csrw(csr, tmp));
        end procedure;

        -- Sets up the registers, the TCM and the traps, then enters the field with an ecall
        -- x10-x15 work, x16 x17 data, x18 x19 PMP values for the field
        -- x27 bench registers, x28 x29 trap handler, x30 x31 debug handler
        procedure write_start is
            variable loop_at : natural;
        begin
            pc := 0;
            op(li(16, DATA_AT));
            op(li(17, 16#9400#));
            op(li(27, IO));
            for r in 10 to 19 loop
                if r < 16 or r > 17 then
                    op(addi(r, 0, rand.int(0, 2047) * boolean'pos(r < 16)));
                end if;
            end loop;

            -- Copy the handler and the field to the TCM
            for part in 0 to 1 loop
                op(li(20, HANDLER_AT + part * (FIELD_AT - HANDLER_AT)));
                op(li(21, TCM + HANDLER_AT + part * (FIELD_AT - HANDLER_AT)));
                op(li(22, TCM + HANDLER_AT + part * (FIELD_AT - HANDLER_AT) + FIELD_LEN));
                loop_at := pc;
                op(lw(23, 20, 0));
                op(sw(23, 21, 0));
                op(addi(20, 20, 4));
                op(addi(21, 21, 4));
                op(branch(6, 21, 22, loop_at - pc));
            end loop;

            -- Standard traps, their handler and the enabled lines
            op(csrw(16#7C0#, 0));
            op(li(20, HANDLER_AT + TCM * rand.int(0, 1)));
            op(csrw(16#305#, 20));
            op(li(20, 16#888#));
            op(csrw(16#304#, 20));

            -- First return address: an ecall
            op(li(24, FIELD_AT + FIELD_LEN - 8));
            op(csrw(16#341#, 24));
            op(sw(0, 27, R_START));
            op(ECALL);
            assert pc <= HANDLER_AT severity failure;
        end procedure;

        -- Lists the instructions in and around the debugger's code
        procedure list_borders is
        begin
            k   := 0;
            gap := rand.int(0, 1);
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
            if gap = 0 then
                border(DEBUG_END);
            end if;
            n_borders <= k;
        end procedure;

        -- Debug handler, in the entry page and the program buffer
        procedure write_debugger is
        begin
            if gap = 1 then
                pc := BUFFER_AT - 2;
                op(addi(10, 10, rand.int(0, 2047)));
                pc := DEBUG_END - 2;
                op(addi(10, 10, rand.int(0, 2047)));
            end if;

            -- Stop whoever runs on behind the code
            for a in 0 to 1 loop
                pc := BUFFER_END + 16#10# + a * (DEBUG_END - BUFFER_END);
                op(ECALL);
            end loop;

            -- Entry page: report the address, and access memory
            pc := DEBUG_AT;
            op(csrr(31, 16#7B1#));
            op(sw(31, 27, R_DPC));
            for i in 1 to 4 loop
                op(lw(30, 27, R_PEEK));
                touch;
            end loop;
            op(jump(BUFFER_AT + 4 * gap - pc));

            -- Program buffer: choose where to resume, and leave by a jump
            pc := BUFFER_AT + 4 * gap;
            load_csr(16#7B1#, R_DPC, 31);
            op(lw(30, 27, R_PEEK));
            op(lw(30, 30, 0));
            op(lw(30, 27, R_LEAP));
            op(itype(0, 30, 0, 0, 16#67#));
            pc := BUFFER_END - 4;
            op(jump(DEBUG_AT + 16#7C# - pc));

            -- Entry page again: choose the mode, and resume
            pc := DEBUG_AT + 16#7C#;
            load_csr(16#7B0#, R_DCSR, 31);
            op(jump(DEBUG_END - 4 - 4 * gap - pc));
            pc := DEBUG_END - 4 - 4 * gap;
            op(DRET);
        end procedure;

        -- Trap handler: draws new settings and returns somewhere random
        procedure write_handler is
        begin
            pc := HANDLER_AT;
            -- A stray mret must not lead into the middle of this handler
            op(csrw(16#341#, 24));
            op(csrr(29, 16#342#));
            op(sw(29, 27, R_CAUSE));
            for i in 0 to ENTRIES - 1 loop
                load_csr(16#3B0# + i, R_ADDR + 4 * i, 28);
            end loop;
            load_csr(16#3A0#, R_CFG, 28);
            -- Read these before more entries can lock, because the field may run next
            op(lw(18, 27, R_LOCK));
            op(lw(19, 27, R_ADDR + 4 * 6));
            load_csr(16#3A1#, R_CFG + 4, 28);
            load_csr(16#3A2#, R_CFG + 8, 28);
            load_csr(16#341#, R_MEPC, 28);
            op(lw(29, 27, R_POINTER));
            load_csr(16#300#, R_MSTATUS, 28);
            -- MPRV decides whose access this is
            op(lw(28, 29, 0));
            op(MRET);
            assert pc <= HANDLER_AT + FIELD_LEN severity failure;
        end procedure;

        -- Field of random instructions, with a list of their addresses
        procedure write_field is
            variable n   : natural := 0;
            variable rd  : natural;
            variable r1  : natural;
            variable r2  : natural;
            variable f3  : natural;
            variable imm : natural;
        begin
            pc := FIELD_AT;
            while pc < FIELD_AT + FIELD_LEN - 24 loop
                starts(n) <= pc;
                n := n + 1;
                case rand.int(0, 23) is
                    -- c.addi and addi
                    when 0 to 8 =>
                        rd  := rand.int(10, 15);
                        imm := rand.int(0, 31);
                        op("0000" & u(rd, 5) & u(imm, 5) & "01");
                    when 9 to 13 =>
                        r1  := rand.int(10, 15);
                        rd  := rand.int(10, 15);
                        imm := rand.int(0, 2047);
                        op(addi(rd, r1, imm));
                    when 14 | 15 =>
                        rd  := rand.int(10, 15);
                        r1  := rand.int(16, 17);
                        imm := 4 * rand.int(0, 63);
                        op(lw(rd, r1, imm));
                    when 16 =>
                        rd  := rand.int(10, 15);
                        r1  := rand.int(16, 17);
                        imm := 4 * rand.int(0, 63);
                        op(sw(rd, r1, imm));
                    when 17 =>
                        f3 := rand.int(4, 7);
                        r1 := rand.int(10, 15);
                        r2 := rand.int(10, 15);
                        op(branch(f3, r1, r2, 4));
                    when 18       => op(ECALL);
                    when 19       => op(EBREAK);
                    when 20       => op(FENCE);
                    when 21       => op(MRET);
                    -- PMP writes
                    when 22       => op(csrw(16#3A1#, 18));
                    when others   => op(csrw(16#3B6#, 19));
                end case;
            end loop;
            for i in 0 to 5 loop
                op(ECALL);
            end loop;
            n_starts <= n;
        end procedure;
    begin
        rand.seed(SEED, 90001);
        for run in 1 to RUNS loop
            -- New program
            resetn <= '0';
            code   := (others => NOP16);
            write_start;
            list_borders;
            write_debugger;
            write_handler;
            write_field;
            image  <= code;
            locked <= rand.int(0, 2) = 0;
            load   <= rand.int(0, 3);
            wait_rising(clk, 4);

            -- Run it for some trap handler visits
            resetn <= '1';
            wait until visited >= VISITS for VISITS * 400 us;
            sb.check(
                visited >= VISITS,
                "run " & integer'image(run) & " stops after " & integer'image(visited) & " traps");
            exit when sb.errors > 20;
        end loop;

        -- Let the monitor check its counts
        stopped <= true;
        wait for 1 ns;
        report "tile_pmp_tb: seed " & integer'image(SEED) & ", " & integer'image(sb.errors) & " failed";
        sb.finish("TILE_PMP_TB", expected_errors => boolean'pos(NO_DRETM));
        wait;
    end process;
end architecture;
