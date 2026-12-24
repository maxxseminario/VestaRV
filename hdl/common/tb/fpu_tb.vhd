-- VestaRV: FPU testbench
-- Runs both FPUs on reference vectors from a file and checks results and flags
-- Also checks the run time, the done pulse and that results are held

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.periph_tb_pkg.all;

entity fpu_tb is
    generic (
        VECFILE  : string  := "fpu_vectors.txt";

        -- Limit on printed mismatches
        MAX_SHOW : integer := 50
    );
end entity;

architecture tb of fpu_tb is
    -- === Signal declarations ===
    -- Clock and reset
    signal clk    : std_logic := '0';
    signal resetn : std_logic := '0';

    -- Multi-cycle FPU
    signal fpu_start : std_logic := '0';
    signal fp_op     : std_logic_vector(3 downto 0) := (others => '0');
    signal rm        : std_logic_vector(2 downto 0) := (others => '0');
    signal fp_a      : std_logic_vector(31 downto 0) := (others => '0');
    signal fp_b      : std_logic_vector(31 downto 0) := (others => '0');
    signal fp_c      : std_logic_vector(31 downto 0) := (others => '0');
    signal fpu_done  : std_logic;
    signal fp_result : std_logic_vector(31 downto 0);
    signal fp_flags  : std_logic_vector(4 downto 0);

    -- Combinational FPU
    signal fp_s_op     : std_logic_vector(3 downto 0) := (others => '0');
    signal fp_s_a      : std_logic_vector(31 downto 0) := (others => '0');
    signal fp_s_b      : std_logic_vector(31 downto 0) := (others => '0');
    signal fp_s_result : std_logic_vector(31 downto 0);
    signal fp_s_flags  : std_logic_vector(4 downto 0);

    -- Cycles in which done or the result broke the hold rule
    signal hold_fail : natural := 0;

    -- Pass and fail counts
    shared variable sb : scoreboard;

    -- === Tables for reports and timing ===
    -- Operation names, in the order of the vector file
    type name_arr is array(0 to 12) of string(1 to 10);
    constant MNAMES : name_arr := (
        "FADD      ","FSUB      ","FMUL      ","FDIV      ","FSQRT     ",
        "FMADD     ","FMSUB     ","FNMSUB    ","FNMADD    ","FCVT_W_S  ",
        "FCVT_WU_S ","FCVT_S_W  ","FCVT_S_WU ");
    type sname_arr is array(0 to 8) of string(1 to 8);
    constant SNAMES : sname_arr := (
        "FSGNJ   ","FSGNJN  ","FSGNJX  ","FEQ     ","FLT     ",
        "FLE     ","FMIN    ","FMAX    ","FCLASS  ");

    -- Shortest and longest run of each operation
    type int13 is array (0 to 12) of natural;

    -- === Text helpers ===
    -- One hex digit to integer
    function digit(c : character) return natural is
    begin
        case c is
            when '0' to '9' => return character'pos(c) - character'pos('0');
            when 'A' to 'F' => return character'pos(c) - character'pos('A') + 10;
            when 'a' to 'f' => return character'pos(c) - character'pos('a') + 10;
            when others     => return 0;
        end case;
    end function;

    -- Reads one hex field and the space after it
    procedure read_hex(
        vec   : inout line;
        value : out   std_logic_vector) is
        variable n : unsigned(value'length - 1 downto 0) := (others => '0');
        variable c : character;
    begin
        for i in 1 to value'length / 4 loop
            read(vec, c);
            n := shift_left(n, 4) or to_unsigned(digit(c), n'length);
        end loop;
        value := std_logic_vector(n);
        if vec'length > 0 then
            read(vec, c);
        end if;
    end procedure;

    -- === Component declarations ===
    component fpu is
        port (
            clk       : in  std_logic;
            resetn    : in  std_logic;
            fpu_start : in  std_logic;
            fp_op     : in  std_logic_vector(3 downto 0);
            rm        : in  std_logic_vector(2 downto 0);
            fp_a      : in  std_logic_vector(31 downto 0);
            fp_b      : in  std_logic_vector(31 downto 0);
            fp_c      : in  std_logic_vector(31 downto 0);
            fpu_done  : out std_logic;
            fp_result : out std_logic_vector(31 downto 0);
            fp_flags  : out std_logic_vector(4 downto 0)
        );
    end component;

    component fpu_simple is
        port (
            fp_s_op     : in  std_logic_vector(3 downto 0);
            fp_s_a      : in  std_logic_vector(31 downto 0);
            fp_s_b      : in  std_logic_vector(31 downto 0);
            fp_s_result : out std_logic_vector(31 downto 0);
            fp_s_flags  : out std_logic_vector(4 downto 0)
        );
    end component;

begin

    -- === Devices under test ===
    -- Multi-cycle FPU
    dut_multi : fpu
        port map (
            clk       => clk,
            resetn    => resetn,
            fpu_start => fpu_start,
            fp_op     => fp_op,
            rm        => rm,
            fp_a      => fp_a,
            fp_b      => fp_b,
            fp_c      => fp_c,
            fpu_done  => fpu_done,
            fp_result => fp_result,
            fp_flags  => fp_flags
        );

    -- Combinational FPU
    dut_simple : fpu_simple
        port map (
            fp_s_op     => fp_s_op,
            fp_s_a      => fp_s_a,
            fp_s_b      => fp_s_b,
            fp_s_result => fp_s_result,
            fp_s_flags  => fp_s_flags
        );

    -- === Clock and output check ===
    clock_gen(clk, 10 ns);
    time_limit("FPU_TB", 100 ms);

    -- Done must be one pulse, and result and flags may change only with it
    hold_check : process(clk)
        variable last_done : std_logic := '0';
        variable last      : std_logic_vector(36 downto 0) := (others => '0');
    begin
        if rising_edge(clk) and resetn = '1' then
            if (fpu_done = '1' and last_done = '1') or
               (fpu_done = '0' and fp_result & fp_flags /= last) then
                hold_fail <= hold_fail + 1;
            end if;
            last_done := fpu_done;
            last      := fp_result & fp_flags;
        end if;
    end process;

    -- === Tests ===
    -- Reads the vector file and checks each line
    stim : process
        file vectors     : text;
        variable fstatus : file_open_status;

        -- One vector: kind, operation, rounding, operands, expected result and flags
        variable kind      : std_logic_vector(3 downto 0);
        variable op        : natural;
        variable rnd       : std_logic_vector(3 downto 0);
        variable a         : std_logic_vector(31 downto 0);
        variable b         : std_logic_vector(31 downto 0);
        variable c         : std_logic_vector(31 downto 0);
        variable exp       : std_logic_vector(31 downto 0);
        variable exp_flags : std_logic_vector(7 downto 0);

        -- Vectors read, vectors that differ, and those that round up to the smallest normal number
        variable nvec  : natural := 0;
        variable nfail : natural := 0;
        variable ntiny : natural := 0;

        -- Shortest and longest run of each operation, 0 until it has run
        variable cmin : int13 := (others => 0);
        variable cmax : int13 := (others => 0);

        -- Reads the next line of the file
        procedure read_vector is
            variable vec : line;
            variable bcd : std_logic_vector(7 downto 0);
        begin
            readline(vectors, vec);
            read_hex(vec, kind);
            read_hex(vec, bcd);
            read_hex(vec, rnd);
            read_hex(vec, a);
            read_hex(vec, b);
            read_hex(vec, c);
            read_hex(vec, exp);
            read_hex(vec, exp_flags);
            deallocate(vec);
            op   := 10 * to_integer(unsigned(bcd(7 downto 4))) + to_integer(unsigned(bcd(3 downto 0)));
            nvec := nvec + 1;
        end procedure;

        -- Compares one result, and prints the first mismatches
        procedure check_result(
            name  : in string;
            got   : in std_logic_vector(31 downto 0);
            flags : in std_logic_vector(4 downto 0)) is
        begin
            if got /= exp or flags /= exp_flags(4 downto 0) then
                nfail := nfail + 1;
                if nfail <= MAX_SHOW then
                    report "MISMATCH " & name & " rm=" & hex(rnd) & " a=" & hex(a) & " b=" & hex(b) & " c=" & hex(c)
                         & " exp=" & hex(exp) & "/" & hex(exp_flags(4 downto 0))
                         & " got=" & hex(got) & "/" & hex(flags) severity warning;
                end if;
            end if;
        end procedure;

        -- Combinational FPU
        procedure test_simple is
        begin
            fp_s_op <= std_logic_vector(to_unsigned(op, 4));
            fp_s_a  <= a;
            fp_s_b  <= b;
            wait for 2 ns;
            check_result("simple " & SNAMES(op), fp_s_result, fp_s_flags);
        end procedure;

        -- Multi-cycle FPU: start it and change the inputs while it runs
        procedure test_multi is
            variable pulse     : boolean;
            variable cyc       : natural := 0;
            variable got       : std_logic_vector(31 downto 0);
            variable got_flags : std_logic_vector(4 downto 0);
        begin
            pulse := nvec mod 3 = 0;
            if exp(30 downto 0) = "0000000" & x"800000" and exp_flags(1) = '1' then
                ntiny := ntiny + 1;
            end if;
            fp_op     <= std_logic_vector(to_unsigned(op, 4));
            rm        <= rnd(2 downto 0);
            fp_a      <= a;
            fp_b      <= b;
            fp_c      <= c;
            fpu_start <= '1';
            loop
                wait_rising(clk);
                cyc := cyc + 1;
                if cyc = 1 then
                    fp_a  <= not a;
                    fp_b  <= not b;
                    fp_c  <= not c;
                    fp_op <= not fp_op;
                    rm    <= not rm;
                    if pulse then
                        fpu_start <= '0';
                    end if;
                end if;
                exit when fpu_done = '1';
                assert cyc <= 400
                    report "TIMEOUT multi " & MNAMES(op) & " (no done)"
                    severity failure;
            end loop;
            got       := fp_result;
            got_flags := fp_flags;
            fpu_start <= '0';

            -- A held start needs one low cycle; a pulsed one does not
            if not pulse then
                wait_rising(clk);
            end if;
            wait_rising(clk, (nvec / 3) mod 4);

            -- Track the shortest and longest run
            if cmin(op) = 0 or cyc < cmin(op) then
                cmin(op) := cyc;
            end if;
            if cyc > cmax(op) then
                cmax(op) := cyc;
            end if;
            check_result("multi " & MNAMES(op) & " cyc=" & integer'image(cyc), got, got_flags);
        end procedure;

        -- Prints and checks the run time of each operation
        procedure check_latency is
        begin
            report "---- per-op done-latency (clk edges start->done) ----";
            for i in cmin'range loop
                if cmin(i) > 0 then
                    report "  " & MNAMES(i) & " min=" & integer'image(cmin(i)) & " max=" & integer'image(cmax(i));
                    sb.check(cmax(i) <= 80, "latency bound of " & MNAMES(i));
                end if;
            end loop;
        end procedure;
    begin
        file_open(fstatus, vectors, VECFILE, read_mode);
        assert fstatus = open_ok
            report "FPU_TB: cannot open vector file '" & VECFILE & "'"
            severity failure;

        -- Reset, released away from a clock edge
        resetn <= '0';
        wait for 23 ns;
        resetn <= '1';
        wait_rising(clk);

        while not endfile(vectors) loop
            read_vector;
            if kind = x"1" then
                test_simple;
            else
                test_multi;
            end if;
        end loop;
        check_latency;

        -- Verdict
        report "FPU_TB: vectors=" & integer'image(nvec) & " failures=" & integer'image(nfail);
        sb.check(nvec > 0, "the vector file is not empty");
        sb.check(nfail = 0, integer'image(nfail) & " vectors differ");
        sb.check(hold_fail = 0, "done or result not held in " & integer'image(hold_fail) & " cycles");
        sb.check(ntiny > 0, "a vector rounds up to the smallest normal number with underflow");
        sb.finish("FPU_TB");
        wait;
    end process;

end tb;
