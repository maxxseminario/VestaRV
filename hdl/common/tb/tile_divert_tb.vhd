-- VestaRV: interrupts and debug halts against shared-memory stalls
-- Directed loops must take every request within a few bus accesses
-- Random programs must end the same on a disturbed and an undisturbed tile
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.MemoryMap.all;
use work.periph_tb_pkg.all;
use work.prog_tb_pkg.all;

entity tile_divert_tb is
    generic (
        SEED     : positive := 1;
        IF_AHEAD : boolean  := true;
        -- Random programs, and repeats of every directed case
        RUNS     : natural  := 60;
        REPEATS  : positive := 2;
        -- Core with U-mode, where half of the programs run in U-mode
        UMODE    : boolean  := false;
        -- Also run loops, handlers and the stack from shared memory
        FROM_SHARED : boolean := true
    );
end entity;

architecture sim of tile_divert_tb is
    -- === Constants and types ===
    -- Shared address width, and bus masters: the tile and three others
    constant AW : natural := 15;
    constant N  : natural := 4;

    -- Memory words, and results of the two tiles
    type words_t is array (natural range <>) of word_t;
    type result_t is array (0 to 1) of words_t(0 to 7);
    type pair_t is array (0 to 1) of word_t;
    type naturals_t is array (natural range <>) of natural;

    -- Program map in bytes; handlers and body have the same offsets in the TCM
    constant DEBUG_AT   : natural := 16#180#;
    constant HANDLER_AT : natural := 16#200#;
    constant BODY_AT    : natural := 16#400#;
    constant TCM        : natural := 16#8000#;

    -- Bench registers: a write to an interrupt slot drops its line, a read returns it
    constant IO      : natural := 16#10000#;
    constant R_DCSR  : natural := 16#60#;
    constant R_MSTATUS : natural := 16#64#;
    constant R_MIE   : natural := 16#70#;
    constant R_STEP  : natural := 16#68#;
    constant R_INSTR : natural := 16#6C#;
    constant R_REGS  : natural := 16#80#;
    constant R_DONE  : natural := 16#100#;
    constant R_START : natural := 16#104#;
    constant DATA_AT : natural := 16#200#;
    constant STACK_AT : natural := 16#300#;

    -- The three interrupt lines and the halt request
    constant MSI : natural := 0;
    constant MTI : natural := 1;
    constant MEI : natural := 2;
    constant HALT : natural := 3;

    -- Vectors of the three lines in the table of the legacy interrupts
    constant VECTOR : naturals_t(0 to 2) := (IRQB_CLINT_MSIP, IRQB_CLINT_MTIP, IRQB_EXT_MEIP);

    -- Custom instructions: wake up, sleep and return from a legacy interrupt
    constant IGNITE     : word_t := x"0200100B";
    constant EXTINGUISH : word_t := x"0000100B";
    constant IRET       : word_t := x"0000000B";

    -- === Signal declarations ===
    -- Clock, reset and the program under test
    signal clk     : std_logic := '0';
    signal resetn  : std_logic_vector(0 to 1) := "00";
    signal image   : image_t(0 to 1023) := (others => NOP16);

    -- Requests to the tiles and results from them
    signal line      : std_logic_vector(0 to 2) := "000";
    signal ack       : std_logic_vector(0 to 2) := "000";
    signal haltreq   : std_logic := '0';
    signal halted    : std_logic_vector(0 to 1);
    signal trapped   : std_logic_vector(0 to 1);
    signal step      : std_logic := '0';
    -- Amount of contention and stalls, 0 for none
    signal load      : natural := 0;
    signal started   : std_logic_vector(0 to 1);
    signal finished  : std_logic_vector(0 to 1);
    signal result    : result_t;
    signal store_sig : pair_t;
    signal accesses  : naturals_t(0 to 1);

    -- Counts the checks
    shared variable sb : scoreboard;

    -- === Compressed instructions ===
    -- Add of a constant
    function c_addi(
        rd  : natural;
        imm : integer) return half_t is
        constant i : std_logic_vector(5 downto 0) := s(imm, 6);
    begin
        return "000" & i(5) & u(rd, 5) & i(4 downto 0) & "01";
    end function;

    -- Branch if x9 is zero
    function c_beqz_x9(offset : integer) return half_t is
        constant i : std_logic_vector(8 downto 0) := s(offset, 9);
    begin
        return "110" & i(8) & i(4 downto 3) & "001" & i(7 downto 6) & i(2 downto 1) & i(5) & "01";
    end function;
begin
    clock_gen(clk, 10 ns);

    -- === Tiles, bus and memory ===
    -- One disturbed tile and one undisturbed tile
    systems: for t in 0 to 1 generate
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
        signal lines      : std_logic_vector(0 to 2);
        signal halt_in    : std_logic;
        signal other_req  : std_logic_vector(N-1 downto 1) := (others => '0');
        signal other_we   : std_logic_vector(4*N-1 downto 4) := (others => '0');
        signal other_addr : std_logic_vector(AW*N-1 downto AW) := (others => '0');
    begin
        req(N-1 downto 1)       <= other_req;
        we(4*N-1 downto 4)      <= other_we;
        addr(AW*N-1 downto AW)  <= other_addr;
        lines   <= line when t = 0 else "000";
        halt_in <= haltreq when t = 0 else '0';

        -- Tile under test
        tile: entity work.hart_tile
            generic map (
                SH_AW            => AW,
                ENABLE_IF_AHEAD  => IF_AHEAD,
                ENABLE_ZIHINT    => true,
                ENABLE_TRAPCSR   => true,
                ENABLE_DEBUG     => true,
                ENABLE_ZCMT      => true,
                ENABLE_UMODE     => UMODE,
                DEBUG_ENTRY_ADDR => u(DEBUG_AT, 32)
            )
            port map (
                clk           => clk,
                resetn        => resetn(t),
                hart_id       => x"00000000",
                msip_in       => lines(MSI),
                mtip_in       => lines(MTI),
                meip_in       => lines(MEI),
                dbg_haltreq   => halt_in,
                dbg_halted    => halted(t),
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
                trap_flag     => trapped(t),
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
                resetn   => resetn(t),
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
                resetn       => resetn(t),
                lr_sc        => lrsc,
                gnt          => gnt,
                s_en         => s_en,
                s_we         => s_we,
                s_addr       => s_addr,
                s_we_gated   => s_we_ok,
                sc_fail      => scfail,
                resv_valid_o => resv
            );

        s_stall <= '1' when stall_n > 0 else '0';

        -- Program, data and bench registers, and the other masters
        memory: process
            variable rand    : random_gen;
            -- Data and stack memory
            variable ram     : words_t(0 to 127);
            variable busy    : boolean := false;

            -- What the handlers reported so far, and the line that the last one served
            variable stepped : boolean := false;
            variable retired : unsigned(31 downto 0) := (others => '0');
            variable enabled : boolean := true;
            variable source  : natural := 0;
            -- The hart halted for the halt request that is still high
            variable served  : boolean := false;

            -- Read data of the program, the data and the bench registers
            procedure read_word(a : natural) is
            begin
                if a < IO then
                    s_rdata <= fetch(image, a);
                elsif a >= IO + DATA_AT then
                    s_rdata <= ram(a / 4 mod 128);
                elsif a = IO + R_STEP then
                    s_rdata <= (
                        2      => step,
                        others => '0'
                    );
                    stepped := step = '1';
                else
                    s_rdata <= (others => '0');
                    for i in lines'range loop
                        if a = IO + 4 * (4 * i + 3) then
                            s_rdata(0) <= lines(i);
                        end if;
                    end loop;
                end if;
            end procedure;

            -- A handler serves a line, which must be high
            procedure serve_lines(a : natural) is
            begin
                for i in lines'range loop
                    if t = 0 and a = IO + 4 * (4 * i + 3) then
                        ack(i) <= '1';
                        source := i;
                        sb.check(lines(i) = '1', "a handler served line " & integer'image(i) & ", which is low");
                    end if;
                end loop;
            end procedure;

            -- A halt has cause 3, or 4 after a step; one request halts once
            procedure check_cause(cause : std_logic_vector(2 downto 0)) is
            begin
                sb.check(cause = "011" or (cause = "100" and stepped), "halt with cause " & img(cause));
                sb.check(cause /= "011" or not served, "one request halted the hart twice");
                served := served or cause = "011";
            end procedure;

            -- A step retires one instruction; the rest are from the debug handler
            procedure check_step(total : unsigned(31 downto 0)) is
                constant n : unsigned(31 downto 0) := total - retired;
            begin
                sb.check(
                    not stepped or n = 12 or n = 14,
                    "a step and the debug handler retired " & img(std_logic_vector(n)) & " instructions");
                retired := total;
            end procedure;

            -- Writes to the bench registers, the results and the data
            procedure write_word(a : natural) is
            begin
                serve_lines(a);
                if a = IO + R_DCSR then
                    check_cause(s_wdata(8 downto 6));
                elsif a = IO + R_INSTR then
                    check_step(unsigned(s_wdata));
                elsif a = IO + R_MSTATUS then
                    enabled := s_wdata(7) = '1' or s_wdata(12 downto 11) = "00";
                elsif a = IO + R_MIE then
                    sb.check(
                        enabled and s_wdata(4 * source + 3) = '1',
                        "a disabled interrupt was taken, line " & integer'image(source));
                elsif a = IO + R_START then
                    started(t) <= '1';
                elsif a = IO + R_DONE then
                    finished(t) <= '1';
                elsif a >= IO + R_REGS and a < IO + R_REGS + 32 then
                    result(t)(a / 4 mod 8) <= s_wdata;
                elsif a >= IO + DATA_AT then
                    for b in 0 to 3 loop
                        if s_we_ok(b) = '1' then
                            ram(a / 4 mod 128)(8*b+7 downto 8*b) := s_wdata(8*b+7 downto 8*b);
                        end if;
                    end loop;
                    if a < IO + STACK_AT then
                        store_sig(t) <= std_logic_vector(rotate_left(unsigned(store_sig(t)), 5)) xor
                                        s_wdata xor u(a, 32);
                    end if;
                end if;
            end procedure;

            -- The other masters hold a request until done, then drop it
            procedure draw_other_masters is
            begin
                for m in 1 to N-1 loop
                    if resetn(t) = '0' or done(m) = '1' then
                        other_req(m) <= '0';
                    elsif other_req(m) = '0' and t = 0 and rand.int(0, 40) < load * load then
                        other_req(m) <= '1';
                        other_addr(AW*(m+1)-1 downto AW*m) <= u(16#6000# + rand.int(0, 255), AW);
                        other_we(4*m+3 downto 4*m) <= u(rand.int(0, 15), 4);
                    end if;
                end loop;
            end procedure;
        begin
            rand.seed(SEED, 7 + t);
            loop
                wait until rising_edge(clk);
                ack <= "000" when t = 0 else "ZZZ";
                served := served and halt_in = '1';
                if resetn(t) = '0' then
                    started(t)   <= '0';
                    finished(t)  <= '0';
                    store_sig(t) <= (others => '0');
                    accesses(t)  <= 0;
                    stall_n      <= 0;
                    busy         := false;
                    stepped      := false;
                    ram          := (others => x"00000000");
                else
                    next_stall(rand, busy, stall_n, s_en, load);
                    if done(0) = '1' then
                        accesses(t) <= accesses(t) + 1;
                    end if;
                end if;

                -- Accesses from the tile
                if s_en = '1' and s_owner = "00" then
                    read_word(to_integer(unsigned(s_addr)) * 4);
                    if s_we_ok /= "0000" then
                        write_word(to_integer(unsigned(s_addr)) * 4);
                    end if;
                end if;
                draw_other_masters;
            end loop;
        end process;

        -- A request must not change until it is done
        hold: process
            variable was : std_logic := '0';
            variable old : std_logic_vector(AW + 37 downto 0);
            variable now_v : std_logic_vector(AW + 37 downto 0);
        begin
            wait until rising_edge(clk);
            now_v := addr(AW-1 downto 0) & we(3 downto 0) & lrsc(1 downto 0) & wdata(31 downto 0);
            if we(3 downto 0) = "0000" then
                now_v(31 downto 0) := (others => '0');
            end if;
            if was = '1' and req(0) = '1' and resetn(t) = '1' and now_v /= old then
                sb.check(
                    false,
                    "the request changed from word " & img(old(AW + 37 downto 38)) & " to word " &
                        img(now_v(AW + 37 downto 38)) & " before its release");
            end if;
            was := req(0);
            old := now_v;
        end process;
    end generate;

    -- === Test sequence ===
    -- Writes the programs, runs them and checks the results
    main: process
        variable rand  : random_gen;
        variable code  : image_t(image'range);
        -- Byte address of the next instruction
        variable pc    : natural;
        -- Stack pointer of the program, and the slowest recognition so far
        variable stack : word_t;
        variable worst : natural := 0;

        -- Adds instructions to the program
        procedure op(i : std_logic_vector) is
        begin
            append(code, pc, i);
        end procedure;

        -- Loads an address relative to the program counter, with auipc and addi
        procedure la(
            rd     : natural;
            target : natural) is
            constant from : natural := pc;
        begin
            op(u(0, 20) & u(rd, 5) & u(16#17#, 7));
            op(addi(rd, rd, target - from));
        end procedure;

        -- In a handler: saves the return address in x18 and returns to x19 unless it is 0
        procedure redirect(pc_csr : natural) is
        begin
            op(branch(0, 19, 0, 12));
            op(csrr(18, pc_csr));
            op(csrw(pc_csr, 19));
        end procedure;

        -- Start code: registers, the copy in the TCM, interrupts, and the jump to the body
        -- x8 loop count, x9 set by handlers, x10-x15 work, x16 shared and x17 TCM data
        -- x24 halts taken, x25 interrupts taken, x27 bench registers
        procedure write_start(
            legacy      : boolean;
            user        : boolean;
            body_tcm    : boolean;
            handler_tcm : boolean;
            body_end    : natural) is
            variable handler : natural;
            variable loop_at : natural;
        begin
            stack := u(IO + 16#400#, 32) when FROM_SHARED and rand.int(0, 1) = 1 else x"00009F00";

            -- Set up the stack, base registers and counters
            pc := 0;
            op(li(2, stack));
            op(li(16, IO + DATA_AT));
            op(li(17, 16#9400#));
            op(li(27, IO));
            for r in 8 to 15 loop
                op(addi(r, 0, 0));
            end loop;
            op(addi(19, 0, 0));

            -- Copy the handlers and the body to the TCM
            for part in 0 to 1 loop
                op(addi(20, 0, HANDLER_AT + part * (BODY_AT - HANDLER_AT)));
                op(li(21, TCM + HANDLER_AT + part * (BODY_AT - HANDLER_AT)));
                op(li(22, TCM + HANDLER_AT + 16#8C# + part * (body_end - HANDLER_AT - 16#8C#)));
                loop_at := pc;
                op(lw(23, 20, 0));
                op(sw(23, 21, 0));
                op(addi(20, 20, 4));
                op(addi(21, 21, 4));
                op(branch(6, 21, 22, loop_at - pc));
            end loop;
            handler := HANDLER_AT + TCM * boolean'pos(handler_tcm);

            -- Set up the interrupts
            if legacy then
                op(li(20, IVT_BASE_ADDR));
                for i in VECTOR'range loop
                    op(li(21, jump(handler + 16#20# + 8 * i - IVT_BASE_ADDR - 4 * VECTOR(i))));
                    op(sw(21, 20, 4 * VECTOR(i)));
                end loop;
            else
                -- Standard traps, their handler and the enabled lines
                op(csr(16#7C0#, 0, 5, 0));
                op(li(20, handler));
                op(csrw(16#305#, 20));
                op(li(20, 16#888#));
                op(csrw(16#304#, 20));
                if not user then
                    -- Machine interrupt enable
                    op(csr(16#300#, 8, 6, 0));
                end if;
            end if;
            op(sw(0, 27, R_START));
            op(li(20, BODY_AT + TCM * boolean'pos(body_tcm)));
            if user then
                op(csrw(16#341#, 20));
                -- Return to U-mode with machine interrupts off
                op(csrw(16#300#, 0));
                op(MRET);
            else
                op(itype(0, 20, 0, 0, 16#67#));
            end if;
            assert pc <= DEBUG_AT report "boot code overruns the debug handler" severity failure;
        end procedure;

        -- Debug handler: reports the cause and the instruction count, and sets the step bit
        procedure write_debug_handler is
        begin
            pc := DEBUG_AT;
            op(addi(24, 24, 1));
            op(addi(9, 0, 1));
            op(csrr(29, 16#7B0#));
            op(sw(29, 27, R_DCSR));
            op(csrr(29, 16#B02#));
            op(sw(29, 27, R_INSTR));
            op(lw(28, 27, R_STEP));
            op(csr(16#7B0#, 4, 7, 0));
            op(csr(16#7B0#, 28, 2, 0));
            redirect(16#7B1#);
            op(DRET);
        end procedure;

        -- Standard and legacy interrupt handler
        procedure write_irq_handlers is
        begin
            -- Standard interrupt handler
            pc := HANDLER_AT;
            op(csrr(26, 16#342#));
            op(itype(2, 26, 1, 26));
            op(rtype(0, 27, 26, 0, 26));
            op(sw(0, 26, 0));
            op(lw(23, 26, 0));
            -- A line can rise again: drop it until it is low
            op(branch(1, 23, 0, -8));
            op(jump(HANDLER_AT + 16#64# - pc));

            -- Legacy handler, one entry per line
            pc := HANDLER_AT + 16#20#;
            for i in 0 to 2 loop
                op(addi(26, 27, 4 * (4 * i + 3)));
                op(jump(HANDLER_AT + 16#38# - pc));
            end loop;
            op(sw(0, 26, 0));
            op(lw(23, 26, 0));
            op(branch(1, 23, 0, -8));
            op(jump(HANDLER_AT + 16#54# - pc));

            -- Its end: ignite, so that a sleeping hart stays awake, then iret
            pc := HANDLER_AT + 16#54#;
            op(addi(25, 25, 1));
            op(addi(9, 0, 1));
            op(IGNITE);
            op(IRET);

            -- Second part of the standard handler, up to mret
            pc := HANDLER_AT + 16#64#;
            op(csrr(26, 16#300#));
            op(sw(26, 27, R_MSTATUS));
            op(csrr(26, 16#304#));
            op(sw(26, 27, R_MIE));
            redirect(16#341#);
            op(addi(25, 25, 1));
            op(addi(9, 0, 1));
            op(MRET);
        end procedure;

        -- Stores the registers and reports the end of the program
        procedure epilogue is
        begin
            for r in 10 to 15 loop
                op(sw(r, 27, R_REGS + 4 * (r - 10)));
            end loop;
            op(sw(2, 27, R_REGS + 24));
            op(sw(0, 27, R_DONE));
            op(jump(0));
        end procedure;

        -- Endless loop that only a handler can end
        -- The kind selects the body: counting, memory, sleep, interrupt enables or ecall
        procedure endless_loop(
            kind   : natural;
            legacy : boolean) is
            variable top : natural;
        begin
            code := (others => NOP16);
            pc := BODY_AT;
            if kind = 1 or kind = 4 or (kind > 4 and rand.int(0, 1) = 1) then
                op(NOP16);
            end if;
            if kind = 15 then
                op(li(21, 16#888#));
            end if;
            top := pc;
            if kind >= 2 and kind <= 7 then
                for i in 1 to 3 * rand.int(1, 3) loop
                    if kind = 2 or (kind = 5 and i mod 2 = 0) or (kind > 5 and rand.int(0, 1) = 0) then
                        op(c_addi(10 + i mod 3, 1));
                    else
                        op(addi(10 + i mod 3, 10 + i mod 3, 1));
                    end if;
                end loop;
            end if;
            if kind = 9 then
                op(lw(13, 16, 0));
            elsif kind = 10 then
                -- amoswap.w
                op(rtype(4, 0, 16, 2, 13, 16#2F#));
            elsif kind = 7 and legacy then
                op(EXTINGUISH);
            elsif kind = 7 then
                op(WFI);
            elsif kind = 14 then
                -- Set and clear mstatus.MIE
                op(csr(16#300#, 8, 6, 0));
                op(csr(16#300#, 8, 7, 0));
            elsif kind = 15 then
                -- Set and clear bits of mie
                op(csr(16#304#, 21, 2, 0));
                op(csr(16#304#, 21, 3, 0));
            elsif kind = 16 then
                op(ECALL);
            end if;
            if kind = 2 or kind = 8 or (kind > 5 and rand.int(0, 1) = 0) then
                op(c_beqz_x9(top - pc));
            else
                op(branch(0, 9, 0, top - pc));
            end if;
            if legacy then
                op(IGNITE);
            end if;
            epilogue;
        end procedure;

        -- One instruction that jumps to itself: mret (11), ecall (12) or cm.jt (13)
        procedure self_loop(kind : natural) is
            constant top : natural := BODY_AT + 16#40# + 2 * boolean'pos(kind /= 12) * rand.int(0, 1);
        begin
            code := (others => NOP16);
            pc := BODY_AT;
            la(15, top);
            la(19, top + 6);
            la(20, BODY_AT + 16#80#);
            if kind = 11 then
                op(csr(16#300#, 0, 7, 0));
                op(addi(21, 0, 16#80#));
                -- Previous interrupt enable
                op(csr(16#300#, 21, 2, 0));
                op(csrw(16#341#, 15));
                pc := top;
                op(MRET);
            elsif kind = 12 then
                op(csrw(16#305#, 15));
                pc := top;
                op(ECALL);
            else
                -- Jump table, also stored for the copy in the TCM; jvt holds its address
                op(sw(15, 20, 0));
                op(csrw(16#017#, 20));
                pc := top;
                op(half_t'(x"A002"));
                pc := BODY_AT + 16#80#;
                op(u(top, 32));
            end if;
            pc := top + 6;
            op(addi(13, 18, 0));
            epilogue;
            pc := BODY_AT + 16#84#;
        end procedure;

        -- Goes on in machine mode after an mret to the next instruction; rd counts it
        procedure append_mret(rd : natural) is
        begin
            op(csr(16#300#, 8, 7, 0));
            op(li(31, 16#1880#));
            op(csr(16#300#, 31, 2, 0));
            if rand.int(0, 1) = 0 then
                -- The mret enables interrupts
                la(30, pc + 16);
                op(csrw(16#341#, 30));
            else
                -- The mret disables interrupts; one before it may change mepc
                op(addi(31, 0, 16#80#));
                op(csr(16#300#, 31, 3, 0));
                la(30, pc + 24);
                op(addi(19, 30, 0));
                op(csrw(16#341#, 19));
                op(csr(16#300#, 8, 6, 0));
            end if;
            op(MRET);
            op(addi(19, 0, 0));
            op(c_addi(rd, 1));
            op(csr(16#300#, 8, 6, 0));
        end procedure;

        -- Random program; plain leaves out the CSR instructions
        procedure random_loop(
            passes : natural;
            plain  : boolean) is
            variable top : natural;
            variable rd  : natural;
            variable r1  : natural;
            variable r2  : natural;
            variable off : natural;
        begin
            code := (others => NOP16);
            pc := BODY_AT;
            op(addi(8, 0, passes));
            if rand.int(0, 1) = 1 then
                op(NOP16);
            end if;
            top := pc;
            for i in 1 to rand.int(4, 40) loop
                rd := rand.int(10, 15);
                r1 := rand.int(10, 15);
                r2 := rand.int(10, 15);
                off := 4 * rand.int(0, 7);
                case rand.int(0, 22) is
                    when 0 to 3   => op(c_addi(rd, 2 * rand.int(0, 15) + 1));
                    -- c.add and c.xor
                    when 4 | 5    => op("1001" & u(rd, 5) & u(r2, 5) & "10");
                    when 6        => op("100011" & u(rd - 8, 3) & "01" & u(r2 - 8, 3) & "01");
                    when 7 | 8    => op(addi(rd, r1, rand.int(-2048, 2047)));
                    when 9        => op(rtype(0, r2, r1, 4, rd));
                    -- mul and divu
                    when 10       => op(rtype(1, r2, r1, 0, rd));
                    when 11       => op(rtype(1, r2, r1, 5, rd));
                    when 12       => op(lw(rd, 16, off));
                    when 13       => op(sw(r2, 16, off));
                    when 14       => op(lw(rd, 17, off));
                    when 15       => op(sw(r2, 17, off));
                    when 16       =>
                        op(addi(30, 16, off));
                        -- amoadd.w
                        op(rtype(0, r2, 30, 2, rd, 16#2F#));
                    -- lr.w and sc.w until the store holds
                    when 17 =>
                        op(addi(30, 16, off));
                        op(rtype(8, 0, 30, 2, rd, 16#2F#));
                        op("1001" & u(rd, 5) & u(r2, 5) & "10");
                        op(rtype(12, rd, 30, 2, 31, 16#2F#));
                        op(branch(1, 31, 0, -10));
                    when 18       =>
                        op(branch(rand.int(4, 7), r1, r2, 6));
                        op(c_addi(rd, 7));
                    when 19       =>
                        op(FENCE);
                        op(c_addi(rd, 1));
                    when 20 =>
                        next when plain;
                        append_mret(rd);
                    -- Critical section
                    when 21 =>
                        next when plain;
                        op(csr(16#300#, 8, 7, 0));
                        op(c_addi(rd, 1));
                        op(csr(16#300#, 8, 6, 0));
                    -- Some interrupt lines masked
                    when others =>
                        next when plain;
                        op(li(31, 8 * rand.int(0, 1) + 128 * rand.int(0, 1) + 2048 * rand.int(0, 1)));
                        op(csr(16#304#, 31, 3, 0));
                        op(c_addi(rd, 1));
                        op(csr(16#304#, 31, 2, 0));
                end case;
            end loop;
            op(addi(8, 8, -1));
            op(branch(1, 8, 0, top - pc));
            epilogue;
        end procedure;

        -- Loads the program with its start code and handlers, and releases one tile or both
        procedure start(
            legacy      : boolean;
            user        : boolean;
            body_tcm    : boolean;
            handler_tcm : boolean;
            both        : boolean) is
        begin
            write_start(legacy, user, body_tcm, handler_tcm, pc);
            write_debug_handler;
            write_irq_handlers;
            image   <= code;
            resetn  <= "00";
            line    <= "000";
            haltreq <= '0';
            step    <= '0';
            load    <= 0;
            wait_rising(clk, 4);
            resetn <= "11" when both else "10";
            wait until started(0) = '1' for 200 us;
            sb.check(started(0) = '1', "the program starts");
        end procedure;

        -- One loop with one kind of request
        procedure directed(
            kind        : natural;
            event       : natural;
            legacy      : boolean;
            body_tcm    : boolean;
            handler_tcm : boolean) is
            constant user : boolean := UMODE and not legacy and (kind = 16 or (kind < 11 and rand.int(0, 1) = 1));
            -- Bus accesses until the request, and from there until it is taken
            variable before : natural;
            variable since  : natural;
        begin
            if kind > 10 and kind < 14 then
                self_loop(kind);
            else
                endless_loop(kind, legacy);
            end if;
            start(legacy, user, body_tcm, handler_tcm, both => false);
            load <= rand.int(0, 3);

            -- A sleeping loop needs two: the first may come just before it sleeps
            for i in 1 to 2 loop
                wait_rising(clk, rand.int(100, 400) * (1 + 5 * boolean'pos(kind > 10)));
                before := accesses(0);
                if event = HALT then
                    haltreq <= '1';
                    wait until halted(0) = '1' for 20 us;
                    -- A legacy program holds the request until its end
                    haltreq <= to_sl(legacy);
                else
                    line(event) <= '1';
                    wait until ack(event) = '1' for 20 us;
                    line(event) <= '0';
                    if kind = 16 then
                        sb.check(ack(event) = '1', "an interrupt at an endless ecall in U-mode is not taken");
                        return;
                    end if;
                end if;
                since := accesses(0) - before;
                wait until finished(0) = '1' for 20 us;
                haltreq <= '0';
                exit when finished(0) = '1' or kind /= 7;
            end loop;

            -- Check the response time and the registers
            if finished(0) = '0' then
                sb.check(
                    false,
                    "kind " & integer'image(kind) & " event " & integer'image(event) & " legacy " &
                        boolean'image(legacy) & " U-mode " & boolean'image(user) & " TCM " & boolean'image(body_tcm) &
                        ": not taken in " & integer'image(accesses(0) - before) & " accesses");
            else
                worst := maximum(worst, since);
                sb.check(since <= 20, "recognition took " & integer'image(since) & " accesses");
                wait until rising_edge(clk);
                sb.check(result(0)(6) = stack, "the stack pointer moved");
                sb.check(
                    result(0)(0) = result(0)(1) and result(0)(1) = result(0)(2),
                    "an instruction was lost or repeated");
                sb.check(
                    kind < 11 or kind > 13 or result(0)(3) = result(0)(5),
                    "the hart was at " & img(result(0)(3)));
            end if;
        end procedure;

        -- One random program with random requests
        procedure random_run(run : natural) is
            variable legacy : boolean := rand.int(0, 1) = 1;
            variable user   : boolean := UMODE and not legacy and rand.int(0, 1) = 1;
            -- Mean distance of the requests, redrawn all the time
            variable gap    : natural;
            variable halts  : boolean := rand.int(0, 2) > 0;
            variable idle   : natural := 0;
            -- The hart halted for the pending request
            variable seen   : boolean := false;
        begin
            random_loop(rand.int(3, 15), legacy or user);
            start(
                legacy,
                user,
                body_tcm    => not FROM_SHARED or rand.int(0, 1) = 1,
                handler_tcm => not FROM_SHARED or rand.int(0, 1) = 1,
                both        => true);
            for c in 1 to 400000 loop
                wait until rising_edge(clk);
                if c mod 4096 = 1 then
                    gap := 10 ** rand.int(1, 5);
                    load <= rand.int(0, 3);
                end if;
                for i in line'range loop
                    if ack(i) = '1' then
                        line(i) <= '0';
                    elsif finished(0) = '0' and line(i) = '0' and rand.int(0, 3 * gap) = 0 then
                        line(i) <= '1';
                    end if;
                end loop;
                if halts then
                    step <= '1' when rand.int(0, 3) = 0 and finished(0) = '0' else '0' when rand.int(0, 3) = 0;
                    seen := haltreq = '1' and (seen or halted(0) = '1');
                    if seen and rand.int(0, 30) = 0 then
                        haltreq <= '0';
                    elsif haltreq = '0' and halted(0) = '0' and finished(0) = '0' and rand.int(0, 3 * gap) = 0 then
                        haltreq <= '1';
                    end if;
                end if;
                idle := idle + 1 when finished = "11" and line = "000" and haltreq = '0' and halted(0) = '0' else 0;
                exit when idle = 200 or trapped /= "00";
            end loop;

            -- Both tiles must end with the same results
            sb.check(
                idle = 200,
                "run " & integer'image(run) & " ends, legacy " & boolean'image(legacy) & " halts " &
                    boolean'image(halts) & ", finished " & img(finished) & " lines " & img(line) & " halt " &
                    std_logic'image(haltreq) & std_logic'image(halted(0)) & " trapped " & img(trapped));
            sb.check(trapped = "00", "run " & integer'image(run) & " trapped");
            if idle = 200 then
                sb.check(result(0) = result(1), "run " & integer'image(run) & " registers");
                sb.check(store_sig(0) = store_sig(1), "run " & integer'image(run) & " shared stores");
            end if;
        end procedure;

        -- Every loop with every kind of request
        procedure test_directed is
        begin
            for r in 1 to REPEATS loop
                for kind in 0 to 16 loop
                    for event in MSI to HALT loop
                        for v in 0 to 3 loop
                            -- These kinds have no legacy form
                            next when kind > 10 and (v mod 2 = 1 or r > 1);
                            -- The second mret would be illegal
                            next when kind = 11 and UMODE;
                            next when kind = 16 and (event = HALT or not UMODE);
                            -- A trap disables interrupts
                            next when kind = 12 and event /= HALT;
                            next when sb.errors > 20 or (v >= 2 and not FROM_SHARED);
                            directed(
                                kind        => kind,
                                event       => event,
                                legacy      => v mod 2 = 1,
                                body_tcm    => v >= 2 or not FROM_SHARED,
                                handler_tcm => not FROM_SHARED or rand.int(0, 1) = 1);
                        end loop;
                    end loop;
                end loop;
            end loop;
            report "directed: worst recognition " & integer'image(worst) & " accesses, " &
                   integer'image(sb.errors) & " failed";
        end procedure;

        -- Random programs
        procedure test_random is
        begin
            for run in 1 to RUNS loop
                random_run(run);
                exit when sb.errors > 20;
            end loop;
        end procedure;
    begin
        rand.seed(SEED, 90001);
        test_directed;
        test_random;
        report "tile_divert_tb: seed " & integer'image(SEED) & ", " & integer'image(sb.errors) & " failed";
        sb.finish("TILE_DIVERT_TB");
        wait;
    end process;
end architecture;
