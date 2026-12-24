-- VestaRV: interrupts and debug halts against shared-memory stalls
-- Directed loops must take every request within a few bus accesses
-- Random programs must end the same on a disturbed and an undisturbed tile
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use work.MemoryMap.all;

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

    -- Words, program images and results of the two tiles
    subtype word_t is std_logic_vector(31 downto 0);
    subtype half_t is std_logic_vector(15 downto 0);
    type words_t is array (natural range <>) of word_t;
    type image_t is array (0 to 1023) of half_t;
    type result_t is array (0 to 1) of words_t(0 to 7);
    type pair_t is array (0 to 1) of word_t;
    type nats_t is array (0 to 1) of natural;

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

    -- Vector as a decimal number, for messages
    function num(v : std_logic_vector) return string is
    begin
        return integer'image(to_integer(unsigned(v)));
    end function;

    -- === Signal declarations ===
    -- Clock, reset and the program under test
    signal clk     : std_logic := '0';
    signal stopped : boolean := false;
    signal resetn  : std_logic_vector(0 to 1) := "00";
    signal image   : image_t := (others => x"0001");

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
    signal accesses  : nats_t;
    signal bus_fails : nats_t := (0, 0);
    signal dbg_fails : nats_t := (0, 0);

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
begin
    clk <= not clk after 5 ns when not stopped;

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
            -- Data and stack memory
            variable ram     : words_t(0 to 127);
            variable a       : natural;
            variable s1      : positive := SEED;
            variable s2      : positive := 7 + t;
            variable busy    : boolean := false;
            variable stepped : boolean := false;
            variable instret : unsigned(31 downto 0) := (others => '0');
            variable enabled : boolean := true;
            -- Line that the last handler served
            variable source  : natural := 0;
            variable cause   : natural;

            -- Random integer in a range
            impure function rnd(
                lo : integer;
                hi : integer) return integer is
                variable r : real;
            begin
                uniform(s1, s2, r);
                return lo + integer(floor(r * real(hi - lo + 1)));
            end function;
        begin
            wait until rising_edge(clk);
            ack <= "000" when t = 0 else "ZZZ";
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
                if (s_en = '1' or busy) and stall_n > 0 then
                    busy    := true;
                    stall_n <= stall_n - 1;
                elsif s_en = '1' or busy then
                    busy := false;
                    if load > 0 and rnd(0, 3) < load then
                        stall_n <= rnd(0, 4 * load);
                    end if;
                end if;
                if done(0) = '1' then
                    accesses(t) <= accesses(t) + 1;
                end if;
            end if;

            -- Accesses from the tile
            if s_en = '1' and s_owner = "00" then
                a := to_integer(unsigned(s_addr)) * 4;
                if a < IO then
                    s_rdata <= image(a / 2 mod 1024 + 1) & image(a / 2 mod 1024);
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

                if s_we_ok /= "0000" then
                    for i in lines'range loop
                        if t = 0 and a = IO + 4 * (4 * i + 3) then
                            ack(i) <= '1';
                            source := i;
                            if lines(i) = '0' then
                                report "CHECK FAILED: a handler served line " & integer'image(i) & ", which is low"
                                    severity error;
                                dbg_fails(t) <= dbg_fails(t) + 1;
                            end if;
                        end if;
                    end loop;
                    if a = IO + R_DCSR then
                        cause := to_integer(unsigned(s_wdata(8 downto 6)));
                        if not (cause = 3 or (cause = 4 and stepped)) then
                            report "CHECK FAILED: halt with cause " & integer'image(cause) severity error;
                            dbg_fails(t) <= dbg_fails(t) + 1;
                        end if;
                    elsif a = IO + R_INSTR then
                        -- A step retires one instruction; the rest are from the debug handler
                        if stepped and unsigned(s_wdata) - instret /= 12 and unsigned(s_wdata) - instret /= 14 then
                            report "CHECK FAILED: a step retired " &
                                   integer'image(to_integer(unsigned(s_wdata) - instret) - 11) severity error;
                            dbg_fails(t) <= dbg_fails(t) + 1;
                        end if;
                        instret := unsigned(s_wdata);
                    elsif a = IO + R_MSTATUS then
                        enabled := s_wdata(7) = '1' or s_wdata(12 downto 11) = "00";
                    elsif a = IO + R_MIE then
                        if not enabled or s_wdata(4 * source + 3) = '0' then
                            report "CHECK FAILED: a disabled interrupt was taken, line " & integer'image(source) severity error;
                            dbg_fails(t) <= dbg_fails(t) + 1;
                        end if;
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
                            store_sig(t) <= std_logic_vector(rotate_left(unsigned(store_sig(t)), 5)) xor s_wdata xor u(a, 32);
                        end if;
                    end if;
                end if;
            end if;

            -- The other masters hold a request until done, then drop it
            for m in 1 to N-1 loop
                if resetn(t) = '0' or done(m) = '1' then
                    other_req(m) <= '0';
                elsif other_req(m) = '0' and t = 0 and rnd(0, 40) < load * load then
                    other_req(m) <= '1';
                    other_addr(AW*(m+1)-1 downto AW*m) <= u(16#6000# + rnd(0, 255), AW);
                    other_we(4*m+3 downto 4*m) <= u(rnd(0, 15), 4);
                end if;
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
                report "CHECK FAILED: the request changed from word " & num(old(AW + 37 downto 38)) & " to word " &
                       num(now_v(AW + 37 downto 38)) & " before its release" severity error;
                bus_fails(t) <= bus_fails(t) + 1;
            end if;
            was := req(0);
            old := now_v;
        end process;
    end generate;

    -- === Test sequence ===
    -- Writes the programs, runs them and checks the results
    main: process
        variable s1    : positive := SEED;
        variable s2    : positive := 90001;
        variable code  : image_t;
        -- Byte address of the next instruction
        variable pc    : natural;
        variable fails : natural := 0;
        variable worst : natural := 0;
        variable since : natural;
        variable before : natural;
        variable stack : word_t;

        -- Random integer in a range
        impure function rnd(
            lo : integer;
            hi : integer) return integer is
            variable r : real;
        begin
            uniform(s1, s2, r);
            return lo + integer(floor(r * real(hi - lo + 1)));
        end function;

        -- Counts and reports a failed check
        procedure ok(
            cond : boolean;
            msg  : string) is
        begin
            if not cond then
                fails := fails + 1;
                report "CHECK FAILED: " & msg & " at " & time'image(now) severity error;
            end if;
        end procedure;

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

        -- Instruction formats
        procedure rtype(
            f7     : natural;
            rs2    : natural;
            rs1    : natural;
            f3     : natural;
            rd     : natural;
            opcode : natural := 16#33#) is
        begin
            op32(u(f7, 7) & u(rs2, 5) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(opcode, 7));
        end procedure;
        procedure itype(
            imm    : integer;
            rs1    : integer;
            f3     : integer;
            rd     : integer;
            opcode : natural := 16#13#) is
        begin
            op32(s(imm, 12) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(opcode, 7));
        end procedure;
        procedure csr(
            addr : natural;
            rs1  : natural;
            f3   : natural;
            rd   : natural) is
        begin
            op32(u(addr, 12) & u(rs1, 5) & u(f3, 3) & u(rd, 5) & u(16#73#, 7));
        end procedure;

        -- Common instructions
        procedure addi(
            rd  : integer;
            rs1 : integer;
            imm : integer) is
        begin
            itype(imm, rs1, 0, rd);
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
        impure function jump(
            target : integer;
            from   : integer) return word_t is
            variable i : std_logic_vector(20 downto 0);
        begin
            i := s(target - from, 21);
            return i(20) & i(10 downto 1) & i(11) & i(19 downto 12) & u(16#6F#, 12);
        end function;

        -- Load a full word
        procedure li(
            rd : natural;
            v  : word_t) is
            variable hi : unsigned(31 downto 0);
        begin
            hi := unsigned(v) + 16#800#;
            op32(std_logic_vector(hi(31 downto 12)) & u(rd, 5) & u(16#37#, 7));
            addi(rd, rd, to_integer(signed(v(11 downto 0))));
        end procedure;

        -- Compressed instructions
        procedure c_addi(
            rd  : natural;
            imm : integer) is
            variable i : std_logic_vector(5 downto 0);
        begin
            i := s(imm, 6);
            op16("000" & i(5) & u(rd, 5) & i(4 downto 0) & "01");
        end procedure;
        procedure c_beqz_x9(target : integer) is
            variable i : std_logic_vector(8 downto 0);
        begin
            i := s(target - pc, 9);
            op16("110" & i(8) & i(4 downto 3) & "001" & i(7 downto 6) & i(2 downto 1) & i(5) & "01");
        end procedure;

        -- Load an address relative to the program counter
        procedure la(
            rd     : natural;
            target : natural) is
            constant from : natural := pc;
        begin
            op32(u(0, 20) & u(rd, 5) & u(16#17#, 7));
            addi(rd, rd, target - from);
        end procedure;

        -- In a handler: saves the return address in x18 and returns to x19 unless it is 0
        procedure redirect(pc_csr : natural) is
        begin
            branch(0, 19, 0, pc + 12);
            csr(pc_csr, 0, 2, 18);
            csr(pc_csr, 19, 1, 0);
        end procedure;

        -- Start code and handlers
        -- x8 loop count, x9 set by handlers, x10-x15 work, x16 shared and x17 TCM data
        -- x24 halts taken, x25 interrupts taken, x27 bench registers
        procedure boot(
            legacy      : boolean;
            user        : boolean;
            body_tcm    : boolean;
            handler_tcm : boolean;
            body_end    : natural) is
            variable handler : natural;
            variable loop_at : natural;
        begin
            stack := u(IO + 16#400#, 32) when FROM_SHARED and rnd(0, 1) = 1 else x"00009F00";

            -- Set up the stack, base registers and counters
            pc := 0;
            li(2, stack);
            li(16, u(IO + DATA_AT, 32));
            li(17, x"00009400");
            li(27, u(IO, 32));
            for r in 8 to 15 loop
                addi(r, 0, 0);
            end loop;
            addi(19, 0, 0);

            -- Copy the handlers and the body to the TCM
            for part in 0 to 1 loop
                addi(20, 0, HANDLER_AT + part * (BODY_AT - HANDLER_AT));
                li(21, u(TCM + HANDLER_AT + part * (BODY_AT - HANDLER_AT), 32));
                li(22, u(TCM + HANDLER_AT + 16#8C# + part * (body_end - HANDLER_AT - 16#8C#), 32));
                loop_at := pc;
                lw(23, 20, 0);
                sw(23, 21, 0);
                addi(20, 20, 4);
                addi(21, 21, 4);
                branch(6, 21, 22, loop_at);
            end loop;
            handler := HANDLER_AT + TCM * boolean'pos(handler_tcm);

            -- Set up the interrupts
            if legacy then
                li(20, u(IVT_BASE_ADDR, 32));
                li(21, jump(handler + 16#20#, IVT_BASE_ADDR + 4 * IRQB_CLINT_MSIP));
                sw(21, 20, 4 * IRQB_CLINT_MSIP);
                li(21, jump(handler + 16#28#, IVT_BASE_ADDR + 4 * IRQB_CLINT_MTIP));
                sw(21, 20, 4 * IRQB_CLINT_MTIP);
                li(21, jump(handler + 16#30#, IVT_BASE_ADDR + 4 * IRQB_EXT_MEIP));
                sw(21, 20, 4 * IRQB_EXT_MEIP);
            else
                -- Standard traps, their handler and the enabled lines
                csr(16#7C0#, 0, 5, 0);
                li(20, u(handler, 32));
                csr(16#305#, 20, 1, 0);
                li(20, x"00000888");
                csr(16#304#, 20, 1, 0);
                if not user then
                    -- Machine interrupt enable
                    csr(16#300#, 8, 6, 0);
                end if;
            end if;
            sw(0, 27, R_START);
            li(20, u(BODY_AT + TCM * boolean'pos(body_tcm), 32));
            if user then
                csr(16#341#, 20, 1, 0);
                -- Return to U-mode with machine interrupts off
                csr(16#300#, 0, 1, 0);
                op32(x"30200073");
            else
                itype(0, 20, 0, 0, 16#67#);
            end if;
            assert pc <= DEBUG_AT report "boot code overruns the debug handler" severity failure;

            -- Debug handler
            pc := DEBUG_AT;
            addi(24, 24, 1);
            addi(9, 0, 1);
            csr(16#7B0#, 0, 2, 29);
            sw(29, 27, R_DCSR);
            csr(16#B02#, 0, 2, 29);
            sw(29, 27, R_INSTR);
            lw(28, 27, R_STEP);
            csr(16#7B0#, 4, 7, 0);
            csr(16#7B0#, 28, 2, 0);
            redirect(16#7B1#);
            op32(x"7B200073");

            -- Standard interrupt handler
            pc := HANDLER_AT;
            csr(16#342#, 0, 2, 26);
            itype(2, 26, 1, 26);
            rtype(0, 27, 26, 0, 26);
            sw(0, 26, 0);
            lw(23, 26, 0);
            -- A line can rise again: drop it until it is low
            branch(1, 23, 0, pc - 8);
            op32(jump(HANDLER_AT + 16#64#, pc));
            -- Legacy handler, one entry per line
            pc := HANDLER_AT + 16#20#;
            for i in 0 to 2 loop
                addi(26, 27, 4 * (4 * i + 3));
                op32(jump(HANDLER_AT + 16#38#, pc));
            end loop;
            sw(0, 26, 0);
            lw(23, 26, 0);
            -- A line can rise again: drop it until it is low
            branch(1, 23, 0, pc - 8);
            op32(jump(HANDLER_AT + 16#54#, pc));
            pc := HANDLER_AT + 16#54#;
            addi(25, 25, 1);
            addi(9, 0, 1);
            -- Ignite, so that a sleeping hart stays awake, then iret
            op32(x"0200100B");
            op32(x"0000000B");
            -- Second part of the standard handler, up to mret
            pc := HANDLER_AT + 16#64#;
            csr(16#300#, 0, 2, 26);
            sw(26, 27, R_MSTATUS);
            csr(16#304#, 0, 2, 26);
            sw(26, 27, R_MIE);
            redirect(16#341#);
            addi(25, 25, 1);
            addi(9, 0, 1);
            op32(x"30200073");
        end procedure;

        -- Stores the registers and reports the end of the program
        procedure epilogue is
        begin
            for r in 10 to 15 loop
                sw(r, 27, R_REGS + 4 * (r - 10));
            end loop;
            sw(2, 27, R_REGS + 24);
            sw(0, 27, R_DONE);
            op32(x"0000006F");
        end procedure;

        -- Endless loop that only a handler can end
        -- The kind selects the body: counting, memory, sleep, interrupt enables or ecall
        procedure endless_loop(
            kind   : natural;
            legacy : boolean) is
            variable top : natural;
        begin
            code := (others => x"0001");
            pc := BODY_AT;
            if kind = 1 or kind = 4 or (kind > 4 and rnd(0, 1) = 1) then
                op16(x"0001");
            end if;
            if kind = 15 then
                li(21, x"00000888");
            end if;
            top := pc;
            if kind >= 2 and kind <= 7 then
                for i in 1 to 3 * rnd(1, 3) loop
                    if kind = 2 or (kind = 5 and i mod 2 = 0) or (kind > 5 and rnd(0, 1) = 0) then
                        c_addi(10 + i mod 3, 1);
                    else
                        addi(10 + i mod 3, 10 + i mod 3, 1);
                    end if;
                end loop;
            end if;
            if kind = 9 then
                lw(13, 16, 0);
            elsif kind = 10 then
                -- amoswap.w
                rtype(4, 0, 16, 2, 13, 16#2F#);
            elsif kind = 7 and legacy then
                -- extinguish
                op32(x"0000100B");
            elsif kind = 7 then
                -- wfi
                op32(x"10500073");
            elsif kind = 14 then
                -- Set and clear mstatus.MIE
                csr(16#300#, 8, 6, 0);
                csr(16#300#, 8, 7, 0);
            elsif kind = 15 then
                -- Set and clear bits of mie
                csr(16#304#, 21, 2, 0);
                csr(16#304#, 21, 3, 0);
            elsif kind = 16 then
                -- ecall
                op32(x"00000073");
            end if;
            if kind = 2 or kind = 8 or (kind > 5 and rnd(0, 1) = 0) then
                c_beqz_x9(top);
            else
                branch(0, 9, 0, top);
            end if;
            if legacy then
                -- ignite
                op32(x"0200100B");
            end if;
            epilogue;
        end procedure;

        -- One instruction that jumps to itself: mret (11), ecall (12) or cm.jt (13)
        procedure self_loop(kind : natural) is
            constant top : natural := BODY_AT + 16#40# + 2 * boolean'pos(kind /= 12) * rnd(0, 1);
        begin
            code := (others => x"0001");
            pc := BODY_AT;
            la(15, top);
            la(19, top + 6);
            la(20, BODY_AT + 16#80#);
            if kind = 11 then
                csr(16#300#, 0, 7, 0);
                addi(21, 0, 16#80#);
                -- Previous interrupt enable
                csr(16#300#, 21, 2, 0);
                csr(16#341#, 15, 1, 0);
                code(top / 2) := x"0073";
                code(top / 2 + 1) := x"3020";
            elsif kind = 12 then
                csr(16#305#, 15, 1, 0);
                code(top / 2) := x"0073";
                code(top / 2 + 1) := x"0000";
            else
                -- Jump table, also stored for the copy in the TCM
                code(BODY_AT / 2 + 16#40#) := u(top, 16);
                code(BODY_AT / 2 + 16#41#) := x"0000";
                sw(15, 20, 0);
                -- jvt
                csr(16#017#, 20, 1, 0);
                code(top / 2) := x"A002";
            end if;
            pc := top + 6;
            addi(13, 18, 0);
            epilogue;
            pc := BODY_AT + 16#84#;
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
            code := (others => x"0001");
            pc := BODY_AT;
            addi(8, 0, passes);
            if rnd(0, 1) = 1 then
                op16(x"0001");
            end if;
            top := pc;
            for i in 1 to rnd(4, 40) loop
                rd := rnd(10, 15);
                r1 := rnd(10, 15);
                r2 := rnd(10, 15);
                off := 4 * rnd(0, 7);
                case rnd(0, 22) is
                    when 0 to 3   => c_addi(rd, 2 * rnd(0, 15) + 1);
                    -- c.add and c.xor
                    when 4 | 5    => op16("1001" & u(rd, 5) & u(r2, 5) & "10");
                    when 6        => op16("100011" & u(rd - 8, 3) & "01" & u(r2 - 8, 3) & "01");
                    when 7 | 8    => addi(rd, r1, rnd(-2048, 2047));
                    when 9        => rtype(0, r2, r1, 4, rd);
                    -- mul and divu
                    when 10       => rtype(1, r2, r1, 0, rd);
                    when 11       => rtype(1, r2, r1, 5, rd);
                    when 12       => lw(rd, 16, off);
                    when 13       => sw(r2, 16, off);
                    when 14       => lw(rd, 17, off);
                    when 15       => sw(r2, 17, off);
                    when 16       =>
                        addi(28 + 2, 16, off);
                        -- amoadd.w
                        rtype(0, r2, 30, 2, rd, 16#2F#);
                    -- lr.w and sc.w until the store holds
                    when 17 =>
                        addi(30, 16, off);
                        rtype(8, 0, 30, 2, rd, 16#2F#);
                        op16("1001" & u(rd, 5) & u(r2, 5) & "10");
                        rtype(12, rd, 30, 2, 31, 16#2F#);
                        branch(1, 31, 0, pc - 10);
                    when 18       =>
                        branch(rnd(4, 7), r1, r2, pc + 6);
                        c_addi(rd, 7);
                    -- fence
                    when 19       =>
                        op32(x"0000000F");
                        c_addi(rd, 1);
                    -- mret to the next instruction, back to machine mode
                    when 20 =>
                        next when plain;
                        csr(16#300#, 8, 7, 0);
                        li(31, x"00001880");
                        csr(16#300#, 31, 2, 0);
                        -- The mret enables interrupts
                        if rnd(0, 1) = 0 then
                            la(30, pc + 16);
                            csr(16#341#, 30, 1, 0);
                        else
                            -- The mret disables interrupts; one before it may change mepc
                            addi(31, 0, 16#80#);
                            csr(16#300#, 31, 3, 0);
                            la(30, pc + 24);
                            addi(19, 30, 0);
                            csr(16#341#, 19, 1, 0);
                            csr(16#300#, 8, 6, 0);
                        end if;
                        op32(x"30200073");
                        addi(19, 0, 0);
                        c_addi(rd, 1);
                        csr(16#300#, 8, 6, 0);
                    -- Critical section
                    when 21 =>
                        next when plain;
                        csr(16#300#, 8, 7, 0);
                        c_addi(rd, 1);
                        csr(16#300#, 8, 6, 0);
                    -- Some interrupt lines masked
                    when others =>
                        next when plain;
                        li(31, u(8 * rnd(0, 1) + 128 * rnd(0, 1) + 2048 * rnd(0, 1), 32));
                        csr(16#304#, 31, 3, 0);
                        c_addi(rd, 1);
                        csr(16#304#, 31, 2, 0);
                end case;
            end loop;
            addi(8, 8, -1);
            branch(1, 8, 0, top);
            epilogue;
        end procedure;

        -- Loads the program and releases one tile or both
        procedure start(both : boolean) is
        begin
            image   <= code;
            resetn  <= "00";
            line    <= "000";
            haltreq <= '0';
            step    <= '0';
            load    <= 0;
            for i in 1 to 4 loop
                wait until rising_edge(clk);
            end loop;
            resetn <= "11" when both else "10";
            wait until started(0) = '1' for 200 us;
            ok(started(0) = '1', "the program starts");
        end procedure;

        -- One loop with one kind of request
        procedure directed(
            kind        : natural;
            event       : natural;
            legacy      : boolean;
            body_tcm    : boolean;
            handler_tcm : boolean) is
            constant user : boolean := UMODE and not legacy and (kind = 16 or (kind < 11 and rnd(0, 1) = 1));
        begin
            if kind > 10 and kind < 14 then
                self_loop(kind);
            else
                endless_loop(kind, legacy);
            end if;
            boot(legacy, user, body_tcm, handler_tcm, pc);
            start(false);
            load <= rnd(0, 3);
            -- A sleeping loop needs two: the first may come just before it sleeps
            for i in 1 to 2 loop
                for i in 1 to rnd(100, 400) * (1 + 5 * boolean'pos(kind > 10)) loop
                    wait until rising_edge(clk);
                end loop;
                before := accesses(0);
                if event = HALT then
                    haltreq <= '1';
                    wait until halted(0) = '1' for 20 us;
                    haltreq <= '0';
                else
                    line(event) <= '1';
                    wait until ack(event) = '1' for 20 us;
                    line(event) <= '0';
                    if kind = 16 then
                        ok(ack(event) = '1', "an interrupt at an endless ecall in U-mode is not taken");
                        return;
                    end if;
                end if;
                since := accesses(0) - before;
                wait until finished(0) = '1' for 20 us;
                exit when finished(0) = '1' or kind /= 7;
            end loop;

            -- Check the response time and the registers
            if finished(0) = '0' then
                ok(
                    false,
                    "kind " & integer'image(kind) & " event " & integer'image(event) & " legacy " &
                        boolean'image(legacy) & " U-mode " & boolean'image(user) & " TCM " & boolean'image(body_tcm) &
                        ": not taken in " & integer'image(accesses(0) - before) & " accesses");
            else
                worst := maximum(worst, since);
                ok(since <= 20, "recognition took " & integer'image(since) & " accesses");
                wait until rising_edge(clk);
                ok(result(0)(6) = stack, "the stack pointer moved");
                ok(result(0)(0) = result(0)(1) and result(0)(1) = result(0)(2), "an instruction was lost or repeated");
                ok(kind < 11 or kind > 13 or result(0)(3) = result(0)(5), "the hart was at " & num(result(0)(3)));
            end if;
        end procedure;

        -- One random program with random requests
        procedure random_run(run : natural) is
            variable legacy : boolean := rnd(0, 1) = 1;
            variable user   : boolean := UMODE and not legacy and rnd(0, 1) = 1;
            -- Mean distance of the requests, redrawn all the time
            variable gap    : natural;
            variable halts  : boolean := rnd(0, 2) > 0;
            variable idle   : natural := 0;
            -- The hart halted for the pending request
            variable seen   : boolean := false;
        begin
            random_loop(rnd(3, 15), legacy or user);
            boot(legacy, user, not FROM_SHARED or rnd(0, 1) = 1, not FROM_SHARED or rnd(0, 1) = 1, pc);
            start(true);
            for c in 1 to 400000 loop
                wait until rising_edge(clk);
                if c mod 4096 = 1 then
                    gap := 10 ** rnd(1, 5);
                    load <= rnd(0, 3);
                end if;
                for i in line'range loop
                    if ack(i) = '1' then
                        line(i) <= '0';
                    elsif finished(0) = '0' and line(i) = '0' and rnd(0, 3 * gap) = 0 then
                        line(i) <= '1';
                    end if;
                end loop;
                if halts then
                    step <= '1' when rnd(0, 3) = 0 and finished(0) = '0' else '0' when rnd(0, 3) = 0;
                    seen := haltreq = '1' and (seen or halted(0) = '1');
                    if seen and rnd(0, 30) = 0 then
                        haltreq <= '0';
                    elsif haltreq = '0' and halted(0) = '0' and finished(0) = '0' and rnd(0, 3 * gap) = 0 then
                        haltreq <= '1';
                    end if;
                end if;
                idle := idle + 1 when finished = "11" and line = "000" and haltreq = '0' and halted(0) = '0' else 0;
                exit when idle = 200 or trapped /= "00";
            end loop;

            -- Both tiles must end with the same results
            ok(
                idle = 200,
                "run " & integer'image(run) & " ends, legacy " & boolean'image(legacy) & " halts " &
                    boolean'image(halts) & ", finished " & num(finished) & " lines " & num(line) & " halt " &
                    std_logic'image(haltreq) & std_logic'image(halted(0)) & " trapped " & num(trapped));
            ok(trapped = "00", "run " & integer'image(run) & " trapped");
            if idle = 200 then
                ok(result(0) = result(1), "run " & integer'image(run) & " registers");
                ok(store_sig(0) = store_sig(1), "run " & integer'image(run) & " shared stores");
            end if;
        end procedure;
    begin
        -- === Tests ===
        -- Every loop with every kind of request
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
                        next when fails > 20 or (v >= 2 and not FROM_SHARED);
                        directed(kind, event, v mod 2 = 1, v >= 2 or not FROM_SHARED, not FROM_SHARED or rnd(0, 1) = 1);
                    end loop;
                end loop;
            end loop;
        end loop;
        report "directed: worst recognition " & integer'image(worst) & " accesses, " & integer'image(fails) & " failed";

        -- Random programs
        for run in 1 to RUNS loop
            random_run(run);
            exit when fails > 20;
        end loop;
        fails := fails + bus_fails(0) + bus_fails(1) + dbg_fails(0) + dbg_fails(1);
        report "tile_divert_tb: seed " & integer'image(SEED) & ", " & integer'image(fails) & " failed";
        if fails = 0 then
            report "ALL CHECKS PASSED";
        end if;
        stopped <= true;
        wait;
    end process;
end architecture;
