-- VestaRV: ISA testbench for the bare vesta core, one test image per run
-- The core writes 0xCAFEBABE to a0 on a pass and 0xDEADBEEF on a failure

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library std;
use std.textio.all;
use std.env.all;

entity vesta_isa_tb is
    generic (
        -- Test image path
        TEST_FILE     : string  := "";
        -- Clock period
        CLK_PERIOD_NS : time    := 10 ns;
        -- Longest run in clocks
        WATCHDOG_CYCLES : natural := 300_000;
        -- ISA features of the core, which must match the image build defines
        -- ZIHPM and ZAWRS are off because a single bare core cannot complete their tests
        ENABLE_MUL      : boolean := true;
        ENABLE_DIV      : boolean := true;
        ENABLE_BITMANIP : boolean := true;
        ENABLE_ZICOND   : boolean := true;
        ENABLE_ZCB      : boolean := true;
        ENABLE_ZIMOP    : boolean := true;
        ENABLE_ZIHINT   : boolean := true;
        ENABLE_ZIHPM    : boolean := false;
        ENABLE_ZAWRS    : boolean := false;
        ENABLE_ZABHA    : boolean := true;
        ENABLE_ZACAS    : boolean := true;
        ENABLE_ZICBOZ   : boolean := true;
        ENABLE_ZCMP     : boolean := true;
        ENABLE_ZCMT     : boolean := true;
        ENABLE_ZBKB     : boolean := true;
        ENABLE_ZBKC     : boolean := true;
        ENABLE_ZBKX     : boolean := true;
        ENABLE_ZKN      : boolean := true;
        ENABLE_ZFINX    : boolean := true
    );
end entity vesta_isa_tb;

architecture sim of vesta_isa_tb is

    -- === Constants ===
    -- RAM window, large enough for the whole padded image
    constant RAM_BASE  : unsigned(31 downto 0) := x"00008000";
    constant RAM_WORDS : natural := 16#14000# / 4;

    -- === Signal declarations ===
    -- Clock, reset and run control
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';
    signal running : boolean  := true;

    -- Core-to-RAM bus
    signal data_addr  : std_logic_vector(31 downto 0);
    signal wen        : std_logic_vector(3 downto 0);
    signal write_data : std_logic_vector(31 downto 0);
    signal read_data  : std_logic_vector(31 downto 0);
    signal mask       : std_logic_vector(1 downto 0);

    -- Outputs of the core
    signal a0        : std_logic_vector(31 downto 0);
    signal trap_flag : std_logic;
    signal clk_cpu   : std_logic;

    -- === Memory image ===
    type ram_t is array (0 to RAM_WORDS-1) of std_logic_vector(31 downto 0);

    -- Loads the image, one binary word per line
    -- Returns zeros for a bad file: file_guard reports it, asserts here do not stop
    impure function load_rcf return ram_t is
        variable r     : ram_t := (others => (others => '0'));
        file     f     : text;
        variable status : file_open_status;
        variable ln    : line;
        variable bv    : bit_vector(31 downto 0);
        variable idx   : natural := 0;
    begin
        if TEST_FILE = "" then
            return r;
        end if;
        file_open(status, f, TEST_FILE, read_mode);
        if status /= open_ok then
            return r;
        end if;
        while not endfile(f) and idx < RAM_WORDS loop
            readline(f, ln);
            -- Skips blank lines
            next when ln'length = 0;
            read(ln, bv);
            r(idx) := to_stdlogicvector(bv);
            idx := idx + 1;
        end loop;
        file_close(f);
        report "vesta_isa_tb: loaded " & integer'image(idx) & " words from " & TEST_FILE;
        return r;
    end function;

    -- Memory and its read register
    signal ram   : ram_t := load_rcf;
    signal rdata : std_logic_vector(31 downto 0) := (others => '0');

    -- Word index of a bus address
    function ram_idx(addr : std_logic_vector(31 downto 0)) return natural is
        variable a : unsigned(31 downto 0);
    begin
        a := unsigned(addr) - RAM_BASE;
        return to_integer(a(a'high downto 2)) mod RAM_WORDS;
    end function;

begin

    -- === Clock, reset and file check ===
    -- Stops at time zero when the image is missing or empty
    file_guard : process
        file     f  : text;
        variable st : file_open_status;
    begin
        assert TEST_FILE /= ""
            report "vesta_isa_tb: no TEST_FILE given (pass -gTEST_FILE=<path.rcf>)"
            severity failure;
        file_open(st, f, TEST_FILE, read_mode);
        assert st = open_ok
            report "vesta_isa_tb: cannot open TEST_FILE '" & TEST_FILE & "'"
            severity failure;
        assert not endfile(f)
            report "vesta_isa_tb: TEST_FILE '" & TEST_FILE & "' is empty (0 words)"
            severity failure;
        file_close(f);
        wait;
    end process;

    -- Clock until the test ends
    clk_gen : process
    begin
        while running loop
            clk <= '0';
            wait for CLK_PERIOD_NS / 2;
            clk <= '1';
            wait for CLK_PERIOD_NS / 2;
        end loop;
        wait;
    end process;

    -- Reset for a few cycles
    rst_gen : process
    begin
        resetn <= '0';
        wait for CLK_PERIOD_NS * 4;
        wait until falling_edge(clk);
        resetn <= '1';
        wait;
    end process;

    -- === Memory ===
    -- Byte position within the word
    mask <= data_addr(1 downto 0);

    -- RAM with a registered read and active-low byte writes
    ram_proc : process (clk)
        variable idx : natural;
    begin
        if rising_edge(clk) then
            idx := ram_idx(data_addr);
            if wen(0) = '0' then ram(idx)(7 downto 0)   <= write_data(7 downto 0);   end if;
            if wen(1) = '0' then ram(idx)(15 downto 8)  <= write_data(15 downto 8);  end if;
            if wen(2) = '0' then ram(idx)(23 downto 16) <= write_data(23 downto 16); end if;
            if wen(3) = '0' then ram(idx)(31 downto 24) <= write_data(31 downto 24); end if;
            rdata <= ram(idx);
        end if;
    end process;

    read_data <= rdata;

    -- === Device under test ===
    -- Bare core that starts at the image entry point
    dut : entity work.vesta
        generic map (
            PC_RST_VAL    => x"00008200",
            ENABLE_MUL    => ENABLE_MUL,
            ENABLE_DIV    => ENABLE_DIV,
            ENABLE_BITMANIP => ENABLE_BITMANIP,
            ENABLE_ZICOND => ENABLE_ZICOND,
            ENABLE_ZCB    => ENABLE_ZCB,
            ENABLE_ZIMOP  => ENABLE_ZIMOP,
            ENABLE_ZIHINT => ENABLE_ZIHINT,
            ENABLE_ZIHPM  => ENABLE_ZIHPM,
            ENABLE_ZAWRS  => ENABLE_ZAWRS,
            ENABLE_ZABHA  => ENABLE_ZABHA,
            ENABLE_ZACAS  => ENABLE_ZACAS,
            ENABLE_ZICBOZ => ENABLE_ZICBOZ,
            ENABLE_ZCMP   => ENABLE_ZCMP,
            ENABLE_ZCMT   => ENABLE_ZCMT,
            ENABLE_ZBKB   => ENABLE_ZBKB,
            ENABLE_ZBKC   => ENABLE_ZBKC,
            ENABLE_ZBKX   => ENABLE_ZBKX,
            ENABLE_ZKN    => ENABLE_ZKN,
            ENABLE_ZFINX  => ENABLE_ZFINX
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            sleep            => '0',
            clk_cpu          => clk_cpu,
            hart_id          => (others => '0'),

            data_addr        => data_addr,
            wen              => wen,
            write_data       => write_data,
            read_data        => read_data,
            mask             => mask,
            mem_ready        => '1',

            lr_sc_bus        => open,
            sc_fail_ext      => '0',
            amo_lock         => open,

            irq_vector       => (others => '0'),
            irq_priority     => (others => '0'),
            irq_en           => (others => '0'),
            irq_recursion_en => '0',
            isr_ret          => open,

            trap_flag        => trap_flag,
            a0               => a0
        );

    -- === Verdict ===
    -- Watches a0 and the time limit
    monitor : process
        variable cycles : natural := 0;
    begin
        wait until resetn = '1';
        loop
            wait until rising_edge(clk);
            cycles := cycles + 1;

            if a0 = x"CAFEBABE" then
                report "TEST PASSED: " & TEST_FILE severity note;
                running <= false;
                finish(0);
            elsif a0 = x"DEADBEEF" then
                report "TEST FAILED: " & TEST_FILE severity failure;
            elsif cycles >= WATCHDOG_CYCLES then
                report "TEST TIMED OUT after " & integer'image(cycles)
                       & " cycles: " & TEST_FILE severity failure;
            end if;
        end loop;
    end process;

end architecture sim;