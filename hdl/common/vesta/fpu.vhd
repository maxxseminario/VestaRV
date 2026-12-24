-- VestaRV: iterative multi-cycle single-precision (Zfinx) FPU: fused multiply-add, radix-2 divide/sqrt and conversions
-- One shared normalize-and-round back end; rm arrives already resolved, and fp_flags is {NV,DZ,OF,UF,NX}.
-- Operands are latched at the start edge; the result and flags hold until the next start.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fpu is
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
end entity fpu;

architecture rtl of fpu is
    -- === Constants ===
    -- Operation codes
    constant OP_FADD      : std_logic_vector(3 downto 0) := "0000";
    constant OP_FSUB      : std_logic_vector(3 downto 0) := "0001";
    constant OP_FMUL      : std_logic_vector(3 downto 0) := "0010";
    constant OP_FDIV      : std_logic_vector(3 downto 0) := "0011";
    constant OP_FSQRT     : std_logic_vector(3 downto 0) := "0100";
    constant OP_FMADD     : std_logic_vector(3 downto 0) := "0101";
    constant OP_FMSUB     : std_logic_vector(3 downto 0) := "0110";
    constant OP_FNMSUB    : std_logic_vector(3 downto 0) := "0111";
    constant OP_FNMADD    : std_logic_vector(3 downto 0) := "1000";
    constant OP_FCVT_W_S  : std_logic_vector(3 downto 0) := "1001";
    constant OP_FCVT_WU_S : std_logic_vector(3 downto 0) := "1010";
    constant OP_FCVT_S_W  : std_logic_vector(3 downto 0) := "1011";
    constant OP_FCVT_S_WU : std_logic_vector(3 downto 0) := "1100";

    -- Rounding modes
    constant RM_RNE : std_logic_vector(2 downto 0) := "000";
    constant RM_RTZ : std_logic_vector(2 downto 0) := "001";
    constant RM_RDN : std_logic_vector(2 downto 0) := "010";
    constant RM_RUP : std_logic_vector(2 downto 0) := "011";
    constant RM_RMM : std_logic_vector(2 downto 0) := "100";

    -- Special values and flag patterns
    constant ZERO_MAG : std_logic_vector(30 downto 0) := (others => '0');
    constant INF_MAG  : std_logic_vector(30 downto 0) := (
        30 downto 23 => '1',
        others       => '0'
    );
    constant MAX_MAG  : std_logic_vector(30 downto 0) := (
        23     => '0',
        others => '1'
    );
    constant ONE      : std_logic_vector(31 downto 0) := x"3F800000";
    constant QNAN     : std_logic_vector(31 downto 0) := x"7FC00000";
    constant FL_NONE  : std_logic_vector(4 downto 0)  := "00000";
    constant FL_NV    : std_logic_vector(4 downto 0)  := "10000";
    constant FL_DZ    : std_logic_vector(4 downto 0)  := "01000";

    -- Iteration counts and square-root scaling
    constant NQ   : integer := 27;
    constant SQS  : integer := 14;
    constant SQIT : integer := 28;

    -- === Types ===
    -- Unbiased exponent, wide enough for intermediates
    subtype exp_t is integer range -8192 to 8192;

    -- An operand split into its fields and kind
    type unpacked_t is record
        sign    : std_logic;
        exp     : exp_t;
        mant    : unsigned(23 downto 0);
        is_zero : boolean;
        is_inf  : boolean;
        is_nan  : boolean;
        is_snan : boolean;
    end record;

    -- A packed result and its flags
    type round_out_t is record
        packed : std_logic_vector(31 downto 0);
        flags  : std_logic_vector(4 downto 0);
    end record;

    -- An operation that finishes without the datapath when hit is true.
    type special_t is record
        hit   : boolean;
        value : std_logic_vector(31 downto 0);
        flags : std_logic_vector(4 downto 0);
    end record;

    constant NOT_SPECIAL : special_t := (
        false,
        (others => '0'),
        FL_NONE
    );

    -- An aligned sum before normalization
    type sum_t is record
        acc      : unsigned(127 downto 0);
        e_common : exp_t;
        sign     : std_logic;
        sticky   : std_logic;
        is_zero  : boolean;
    end record;

    -- A normalized significand and exponent
    type norm_t is record
        sig    : unsigned(47 downto 0);
        exp    : exp_t;
        sticky : std_logic;
    end record;

    -- === Bit helpers ===
    -- Boolean to std_logic
    function to_sl(cond : boolean) return std_logic is
    begin
        if cond then
            return '1';
        end if;
        return '0';
    end function;

    -- One bit, or zero when the index is out of range
    function bit_at(
        v : unsigned;
        n : integer) return std_logic is
    begin
        for i in 0 to v'high loop
            if i = n then
                return v(i);
            end if;
        end loop;
        return '0';
    end function;

    -- Whether any bit below the index is set
    function any_below(
        v : unsigned;
        n : integer) return std_logic is
        variable r : std_logic := '0';
    begin
        for i in 0 to v'high loop
            if i < n and v(i) = '1' then
                r := '1';
            end if;
        end loop;
        return r;
    end function;

    -- Index of the highest set bit, negative when there is none
    function msb_index(v : unsigned) return integer is
        variable r : integer := -1;
    begin
        for i in 0 to v'high loop
            if v(i) = '1' then
                r := i;
            end if;
        end loop;
        return r;
    end function;

    -- === Unpack, normalize and round ===
    -- Whether the rounding mode adds one
    function rounds_up(
        mode : std_logic_vector(2 downto 0);
        sign : std_logic;
        g    : std_logic;
        s    : std_logic;
        lsb  : std_logic) return boolean is
    begin
        case mode is
            when RM_RNE => return g = '1' and (s = '1' or lsb = '1');
            when RM_RDN => return sign = '1' and (g = '1' or s = '1');
            when RM_RUP => return sign = '0' and (g = '1' or s = '1');
            when RM_RMM => return g = '1';
            when others => return false;
        end case;
    end function;

    -- Splits a number and normalizes a subnormal
    function unpack(x : std_logic_vector(31 downto 0)) return unpacked_t is
        variable u  : unpacked_t;
        variable e  : integer;
        variable f  : unsigned(22 downto 0);
        variable sh : integer := 0;
    begin
        e := to_integer(unsigned(x(30 downto 23)));
        f := unsigned(x(22 downto 0));
        u.sign    := x(31);
        u.is_zero := e = 0 and f = 0;
        u.is_inf  := e = 255 and f = 0;
        u.is_nan  := e = 255 and f /= 0;
        u.is_snan := u.is_nan and x(22) = '0';
        u.mant    := '1' & f;
        u.exp     := e - 127;
        if u.is_zero then
            u.mant := (others => '0');
            u.exp  := 0;
        elsif e = 0 then
            u.mant := '0' & f;
            for i in 0 to 23 loop
                if u.mant(23) = '0' then
                    u.mant := shift_left(u.mant, 1);
                    sh := sh + 1;
                end if;
            end loop;
            u.exp := -126 - sh;
        end if;
        return u;
    end function;

    -- Moves the leading one to the top of the significand
    function normalize(
        acc        : unsigned;
        e_common   : exp_t;
        sticky_pre : std_logic) return norm_t is
        constant MSB : integer := msb_index(acc);
        variable n   : norm_t;
    begin
        n.sticky := sticky_pre;
        if MSB < 0 then
            n.sig := (others => '0');
            n.exp := 0;
            return n;
        end if;
        n.exp := e_common + MSB;
        if MSB >= 47 then
            n.sig    := resize(shift_right(acc, MSB - 47), 48);
            n.sticky := sticky_pre or any_below(acc, MSB - 47);
        else
            n.sig := resize(shift_left(acc, 47 - MSB), 48);
        end if;
        return n;
    end function;

    -- Underflow is tininess after rounding, and only when inexact.
    function round_pack(
        sign      : std_logic;
        exp_unb   : exp_t;
        sig       : unsigned(47 downto 0);
        sticky_in : std_logic;
        mode      : std_logic_vector(2 downto 0)) return round_out_t is
        variable be        : integer := exp_unb + 127;
        variable shift_amt : integer := 24;
        variable mant      : integer;
        variable g         : std_logic;
        variable s         : std_logic;
        variable nx        : std_logic;
        variable tiny      : boolean;
    begin
        if sig = 0 then
            return (packed => sign & ZERO_MAG, flags => FL_NONE);
        end if;
        -- Tiny unless rounding at full precision would already reach the smallest normal number.
        tiny := be < 0 or (be = 0 and not (sig(47 downto 24) = 2**24 - 1 and
                rounds_up(mode, sign, sig(23), sticky_in or any_below(sig, 23), '1')));

        -- Shift a subnormal result into place
        if be < 1 then
            shift_amt := 25 - be;
            be := 0;
        end if;

        -- Round on the guard and sticky bits
        g    := bit_at(sig, shift_amt - 1);
        s    := sticky_in or any_below(sig, shift_amt - 1);
        nx   := g or s;
        mant := to_integer(shift_right(sig, shift_amt));
        if rounds_up(mode, sign, g, s, to_sl(mant mod 2 = 1)) then
            mant := mant + 1;
        end if;

        -- Rounding carried into the exponent
        if mant >= 2**24 then
            mant := mant / 2;
            be := be + 1;
        end if;
        if be = 0 and mant >= 2**23 then
            be := 1;
        end if;

        -- Overflow gives infinity or the largest number
        if be >= 255 then
            if mode = RM_RTZ or (mode = RM_RDN and sign /= '1') or (mode = RM_RUP and sign /= '0') then
                return (packed => sign & MAX_MAG, flags => "00101");
            end if;
            return (packed => sign & INF_MAG, flags => "00101");
        end if;
        return (packed => sign & std_logic_vector(to_unsigned(be, 8)) &
                          std_logic_vector(to_unsigned(mant mod 2**23, 23)),
                flags  => "000" & (to_sl(tiny) and nx) & nx);
    end function;

    -- === Special cases and alignment ===
    -- Shifts a value into the wide accumulator and reports lost bits
    procedure place48(
        v      : in  unsigned(47 downto 0);
        pos    : in  integer;
        placed : out unsigned(127 downto 0);
        lost   : out std_logic) is
    begin
        if pos >= 0 then
            placed := shift_left(resize(v, 128), pos);
            lost   := '0';
        else
            placed := shift_right(resize(v, 128), -pos);
            lost   := any_below(v, -pos);
        end if;
    end procedure;

    -- NaN, infinity and zero cases of multiply-add
    function fma_special(
        op        : std_logic_vector(3 downto 0);
        mode      : std_logic_vector(2 downto 0);
        m1        : unpacked_t;
        m2        : unpacked_t;
        ad        : unpacked_t;
        prod_sign : std_logic;
        add_sign  : std_logic;
        add_mag   : std_logic_vector(30 downto 0)) return special_t is
        constant INV : boolean := (m1.is_zero and m2.is_inf) or (m1.is_inf and m2.is_zero);
    begin
        if m1.is_nan or m2.is_nan or ad.is_nan or INV then
            return (true, QNAN, to_sl(m1.is_snan or m2.is_snan or ad.is_snan or INV) & "0000");
        elsif m1.is_inf or m2.is_inf then
            if ad.is_inf and add_sign /= prod_sign then
                return (true, QNAN, FL_NV);
            end if;
            return (true, prod_sign & INF_MAG, FL_NONE);
        elsif ad.is_inf then
            return (true, add_sign & INF_MAG, FL_NONE);
        elsif m1.is_zero or m2.is_zero then
            if op = OP_FMUL then
                return (true, prod_sign & ZERO_MAG, FL_NONE);
            elsif not ad.is_zero then
                return (true, add_sign & add_mag, FL_NONE);
            elsif prod_sign = add_sign then
                return (true, prod_sign & ZERO_MAG, FL_NONE);
            end if;
            return (true, to_sl(mode = RM_RDN) & ZERO_MAG, FL_NONE);
        end if;
        return NOT_SPECIAL;
    end function;

    -- NaN, infinity and zero cases of divide
    function div_special(
        n    : unpacked_t;
        d    : unpacked_t;
        sign : std_logic) return special_t is
    begin
        if n.is_nan or d.is_nan then
            return (true, QNAN, to_sl(n.is_snan or d.is_snan) & "0000");
        elsif (n.is_inf and d.is_inf) or (n.is_zero and d.is_zero) then
            return (true, QNAN, FL_NV);
        elsif n.is_inf then
            return (true, sign & INF_MAG, FL_NONE);
        elsif d.is_zero then
            return (true, sign & INF_MAG, FL_DZ);
        elsif d.is_inf or n.is_zero then
            return (true, sign & ZERO_MAG, FL_NONE);
        end if;
        return NOT_SPECIAL;
    end function;

    -- NaN, infinity, zero and negative cases of square root
    function sqrt_special(x : unpacked_t) return special_t is
    begin
        if x.is_nan then
            return (true, QNAN, to_sl(x.is_snan) & "0000");
        elsif x.is_zero then
            return (true, x.sign & ZERO_MAG, FL_NONE);
        elsif x.sign = '1' then
            return (true, QNAN, FL_NV);
        elsif x.is_inf then
            return (true, '0' & INF_MAG, FL_NONE);
        end if;
        return NOT_SPECIAL;
    end function;

    -- Place product and addend on one 128-bit scale and add their signed magnitudes.
    function align_add(
        prod      : unsigned(47 downto 0);
        prod_exp  : exp_t;
        prod_sign : std_logic;
        ad        : unpacked_t;
        add_sign  : std_logic) return sum_t is
        variable r          : sum_t;
        variable add_exp    : exp_t := ad.exp - 23;
        variable pplaced    : unsigned(127 downto 0);
        variable cplaced    : unsigned(127 downto 0);
        variable big        : unsigned(127 downto 0);
        variable small      : unsigned(127 downto 0);
        variable plost      : std_logic;
        variable clost      : std_logic;
        variable big_lost   : std_logic;
        variable small_lost : std_logic;
    begin
        if ad.is_zero then
            add_exp := prod_exp - 200;
        end if;
        if prod_exp >= add_exp then
            r.e_common := prod_exp - 78;
        else
            r.e_common := add_exp - 78;
        end if;
        place48(prod, prod_exp - r.e_common, pplaced, plost);
        place48(resize(ad.mant, 48), add_exp - r.e_common, cplaced, clost);

        -- Order the two by magnitude
        if pplaced >= cplaced then
            big        := pplaced;
            small      := cplaced;
            big_lost   := plost;
            small_lost := clost;
            r.sign     := prod_sign;
        else
            big        := cplaced;
            small      := pplaced;
            big_lost   := clost;
            small_lost := plost;
            r.sign     := add_sign;
        end if;
        r.sticky := big_lost or small_lost;
        if prod_sign = add_sign then
            r.acc     := pplaced + cplaced;
            r.is_zero := r.acc = 0;
            return r;
        end if;
        -- Bits lost from the subtrahend borrow one unit and leave the remainder sticky.
        if small_lost = '1' then
            r.acc := big - small - 1;
        else
            r.acc := big - small;
        end if;
        r.is_zero := r.acc = 0 and r.sticky = '0';
        return r;
    end function;

    -- === Integer conversions ===
    -- Integer to float
    function int_to_float(
        x         : std_logic_vector(31 downto 0);
        is_signed : boolean;
        mode      : std_logic_vector(2 downto 0)) return round_out_t is
        constant NEG : boolean := is_signed and x(31) = '1';
        variable mag : unsigned(31 downto 0) := unsigned(x);
        variable n   : norm_t;
    begin
        if NEG then
            mag := 0 - mag;
        end if;
        n := normalize(resize(mag, 48), 0, '0');
        return round_pack(to_sl(NEG), n.exp, n.sig, '0', mode);
    end function;

    -- Float to integer
    function float_to_int(
        x         : std_logic_vector(31 downto 0);
        is_signed : boolean;
        mode      : std_logic_vector(2 downto 0)) return round_out_t is
        constant U     : unpacked_t := unpack(x);
        constant NEG   : boolean    := U.sign = '1' and not U.is_nan;
        variable mag   : unsigned(63 downto 0);
        variable limit : unsigned(63 downto 0) := (others => '0');
        variable g     : std_logic := '0';
        variable s     : std_logic := '0';
    begin
        -- Align to the integer point, keeping the bits shifted out
        if U.exp > 63 then
            mag := (others => '1');
        elsif U.exp >= 23 then
            mag := shift_left(resize(U.mant, 64), U.exp - 23);
        else
            mag := shift_right(resize(U.mant, 64), 23 - U.exp);
            g   := bit_at(U.mant, 22 - U.exp);
            s   := any_below(U.mant, 22 - U.exp);
        end if;
        if rounds_up(mode, U.sign, g, s, mag(0)) then
            mag := mag + 1;
        end if;

        -- An out-of-range value, infinity or NaN saturates to the limit itself.
        if is_signed then
            limit(30 downto 0) := (others => not to_sl(NEG));
            limit(31)          := to_sl(NEG);
        elsif not NEG then
            limit(31 downto 0) := (others => '1');
        end if;
        if mag > limit then
            return (packed => std_logic_vector(limit(31 downto 0)), flags => FL_NV);
        elsif NEG then
            mag(31 downto 0) := 0 - mag(31 downto 0);
        end if;
        return (packed => std_logic_vector(mag(31 downto 0)), flags => "0000" & (g or s));
    end function;

    -- === Signal declarations ===
    -- Unit states
    type st_t is (
        S_IDLE,
        S_UNPACK,
        S_MUL,
        S_ALIGN,
        S_DIVI,
        S_SQRTI,
        S_CVT,
        S_NORM,
        S_ROUND,
        S_DONE
    );
    signal state : st_t;

    -- Latched request
    signal start_reg : std_logic;
    signal a_lat     : std_logic_vector(31 downto 0);
    signal b_lat     : std_logic_vector(31 downto 0);
    signal c_lat     : std_logic_vector(31 downto 0);
    signal op_lat    : std_logic_vector(3 downto 0);
    signal rm_lat    : std_logic_vector(2 downto 0);

    -- Registered outputs
    signal done_r   : std_logic;
    signal result_r : std_logic_vector(31 downto 0);
    signal flags_r  : std_logic_vector(4 downto 0);

    -- Decoded operands and special cases
    signal raw_b     : std_logic_vector(31 downto 0);
    signal raw_add   : std_logic_vector(31 downto 0);
    signal op_a      : unpacked_t;
    signal op_b      : unpacked_t;
    signal op_c      : unpacked_t;
    signal prod_sign : std_logic;
    signal add_sign  : std_logic;
    signal div_sign  : std_logic;
    signal fma_sc    : special_t;
    signal div_sc    : special_t;
    signal sqrt_sc   : special_t;

    -- Multiply-add stage
    signal m1_r        : unpacked_t;
    signal m2_r        : unpacked_t;
    signal ad_r        : unpacked_t;
    signal prod_sign_r : std_logic;
    signal add_sign_r  : std_logic;
    signal prod48_r    : unsigned(47 downto 0);
    signal pexp_r      : exp_t;

    -- Result before normalization
    signal acc_r     : unsigned(127 downto 0);
    signal ecommon_r : exp_t;
    signal rsign_r   : std_logic;
    signal stky_r    : std_logic;
    signal zero_r    : boolean;
    signal zsign_r   : std_logic;

    -- Normalized result
    signal sig_r     : unsigned(47 downto 0);
    signal eunb_r    : exp_t;
    signal nsticky_r : std_logic;
    signal fsign_r   : std_logic;

    -- Divide and square-root iteration
    signal ua_r       : unpacked_t;
    signal ub_r       : unpacked_t;
    signal drem_r     : unsigned(26 downto 0);
    signal dquot_r    : unsigned(31 downto 0);
    signal sq_rad_r   : unsigned(55 downto 0);
    signal sq_rem_r   : unsigned(29 downto 0);
    signal sq_root_r  : unsigned(27 downto 0);
    signal iter_cnt   : integer range 0 to 63;
    signal decommon_r : exp_t;

    -- Next divide and square-root values
    signal drem_sh      : unsigned(26 downto 0);
    signal drem_next    : unsigned(26 downto 0);
    signal dquot_next   : unsigned(31 downto 0);
    signal dbit         : std_logic;
    signal sq_rem_sh    : unsigned(29 downto 0);
    signal sq_test      : unsigned(29 downto 0);
    signal sq_rem_next  : unsigned(29 downto 0);
    signal sq_root_next : unsigned(27 downto 0);
    signal sq_bit       : std_logic;
begin
    -- === Control ===
    -- Outputs
    fpu_done  <= done_r;
    fp_result <= result_r;
    fp_flags  <= flags_r;

    -- Sequences the states, latches the request and registers the result
    FPU_FSM_SEQ: process(clk, resetn)
        variable ro : round_out_t;

        -- Ends the operation with a result
        procedure finish(
            value : in std_logic_vector(31 downto 0);
            flags : in std_logic_vector(4 downto 0)) is
        begin
            result_r <= value;
            flags_r  <= flags;
            done_r   <= '1';
            state    <= S_DONE;
        end procedure;
    begin
        if resetn = '0' then
            state     <= S_IDLE;
            start_reg <= '0';
            done_r    <= '0';
            result_r  <= (others => '0');
            flags_r   <= (others => '0');
            iter_cnt  <= 0;
        elsif rising_edge(clk) then
            done_r    <= '0';
            start_reg <= fpu_start;

            case state is
                -- Accept a start
                when S_IDLE =>
                    if fpu_start = '1' and start_reg = '0' then
                        a_lat  <= fp_a;
                        b_lat  <= fp_b;
                        c_lat  <= fp_c;
                        op_lat <= fp_op;
                        rm_lat <= rm;
                        state  <= S_UNPACK;
                    end if;

                -- Choose the path, unless a special case ends the operation
                when S_UNPACK =>
                    case op_lat is
                        when OP_FADD | OP_FSUB | OP_FMUL |
                             OP_FMADD | OP_FMSUB | OP_FNMSUB | OP_FNMADD =>
                            if fma_sc.hit then
                                finish(fma_sc.value, fma_sc.flags);
                            else
                                state <= S_MUL;
                            end if;
                        when OP_FDIV =>
                            if div_sc.hit then
                                finish(div_sc.value, div_sc.flags);
                            else
                                iter_cnt <= NQ;
                                state    <= S_DIVI;
                            end if;
                        when OP_FSQRT =>
                            if sqrt_sc.hit then
                                finish(sqrt_sc.value, sqrt_sc.flags);
                            else
                                iter_cnt <= SQIT;
                                state    <= S_SQRTI;
                            end if;
                        when OP_FCVT_W_S | OP_FCVT_WU_S | OP_FCVT_S_W | OP_FCVT_S_WU =>
                            state <= S_CVT;
                        when others =>
                            finish(x"00000000", FL_NONE);
                    end case;

                when S_MUL   => state <= S_ALIGN;
                when S_ALIGN => state <= S_NORM;

                -- One result bit per clock
                when S_DIVI | S_SQRTI =>
                    if iter_cnt = 1 then
                        state <= S_NORM;
                    else
                        iter_cnt <= iter_cnt - 1;
                    end if;

                -- An exact zero needs no rounding
                when S_NORM =>
                    if zero_r then
                        finish(zsign_r & ZERO_MAG, FL_NONE);
                    else
                        state <= S_ROUND;
                    end if;

                when S_ROUND =>
                    ro := round_pack(fsign_r, eunb_r, sig_r, nsticky_r, rm_lat);
                    finish(ro.packed, ro.flags);

                -- Convert between integer and float
                when S_CVT =>
                    if op_lat = OP_FCVT_S_W or op_lat = OP_FCVT_S_WU then
                        ro := int_to_float(a_lat, op_lat = OP_FCVT_S_W, rm_lat);
                    else
                        ro := float_to_int(a_lat, op_lat = OP_FCVT_W_S, rm_lat);
                    end if;
                    finish(ro.packed, ro.flags);

                when others => state <= S_IDLE;
            end case;
        end if;
    end process FPU_FSM_SEQ;

    -- === Operands ===
    -- fadd/fsub run as a*1+b, fmul as a*b+0
    raw_b   <= ONE when op_lat = OP_FADD or op_lat = OP_FSUB else b_lat;
    raw_add <= b_lat when op_lat = OP_FADD or op_lat = OP_FSUB else
               (others => '0') when op_lat = OP_FMUL else
               c_lat;
    op_a    <= unpack(a_lat);
    op_b    <= unpack(raw_b);
    op_c    <= unpack(raw_add);

    -- Signs of the product, addend and quotient
    prod_sign <= op_a.sign xor op_b.sign xor to_sl(op_lat = OP_FNMSUB or op_lat = OP_FNMADD);
    add_sign  <= op_c.sign xor to_sl(op_lat = OP_FSUB or op_lat = OP_FMSUB or op_lat = OP_FNMADD);
    div_sign  <= op_a.sign xor op_b.sign;

    -- Special cases, kept per operation so that each path waits only for its own
    fma_sc  <= fma_special(op_lat, rm_lat, op_a, op_b, op_c, prod_sign, add_sign, raw_add(30 downto 0));
    div_sc  <= div_special(op_a, op_b, div_sign);
    sqrt_sc <= sqrt_special(op_a);

    -- Loads only the operand registers that the operation uses
    OPERAND_SEQ: process(clk)
    begin
        if rising_edge(clk) then
            if resetn = '1' and state = S_UNPACK then
                case op_lat is
                    when OP_FADD | OP_FSUB | OP_FMUL |
                         OP_FMADD | OP_FMSUB | OP_FNMSUB | OP_FNMADD =>
                        m1_r        <= op_a;
                        m2_r        <= op_b;
                        ad_r        <= op_c;
                        prod_sign_r <= prod_sign;
                        add_sign_r  <= add_sign;
                    when OP_FDIV =>
                        ua_r <= op_a;
                        ub_r <= op_b;
                    when OP_FSQRT =>
                        ua_r <= op_a;
                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process OPERAND_SEQ;

    -- === Arithmetic ===
    -- Multiplies the significands
    MULTIPLY_SEQ: process(clk)
    begin
        if rising_edge(clk) then
            if resetn = '1' and state = S_MUL then
                prod48_r <= m1_r.mant * m2_r.mant;
                pexp_r   <= m1_r.exp + m2_r.exp - 46;
            end if;
        end if;
    end process MULTIPLY_SEQ;

    -- Next quotient bit and remainder
    drem_sh    <= shift_left(drem_r, 1);
    dbit       <= to_sl(drem_sh >= resize(ub_r.mant, 27));
    drem_next  <= drem_sh - resize(ub_r.mant, 27) when dbit = '1' else drem_sh;
    dquot_next <= dquot_r(30 downto 0) & dbit;

    -- Divides, one quotient bit per clock
    DIVIDE_SEQ: process(clk)
    begin
        if rising_edge(clk) then
            if resetn = '1' and state = S_DIVI then
                drem_r  <= drem_next;
                dquot_r <= dquot_next;
            elsif resetn = '1' and state = S_UNPACK and op_lat = OP_FDIV and not div_sc.hit then
                -- First quotient bit
                if op_a.mant >= op_b.mant then
                    drem_r  <= resize(op_a.mant - op_b.mant, 27);
                    dquot_r <= to_unsigned(1, 32);
                else
                    drem_r  <= resize(op_a.mant, 27);
                    dquot_r <= (others => '0');
                end if;
            end if;
        end if;
    end process DIVIDE_SEQ;

    -- Next root bit and remainder
    sq_rem_sh    <= sq_rem_r(27 downto 0) & sq_rad_r(55 downto 54);
    sq_test      <= '0' & sq_root_r(26 downto 0) & "01";
    sq_bit       <= to_sl(sq_rem_sh >= sq_test);
    sq_rem_next  <= sq_rem_sh - sq_test when sq_bit = '1' else sq_rem_sh;
    sq_root_next <= sq_root_r(26 downto 0) & sq_bit;

    -- Takes a square root, one root bit per clock
    SQRT_SEQ: process(clk)
        variable e2 : integer;
    begin
        if rising_edge(clk) then
            if resetn = '1' and state = S_SQRTI then
                sq_rem_r  <= sq_rem_next;
                sq_root_r <= sq_root_next;
                sq_rad_r  <= shift_left(sq_rad_r, 2);
            elsif resetn = '1' and state = S_UNPACK and op_lat = OP_FSQRT and not sqrt_sc.hit then
                -- Make the exponent even, so that it halves exactly
                e2 := op_a.exp - 23;
                if e2 mod 2 = 0 then
                    sq_rad_r   <= shift_left(resize(op_a.mant, 56), 2 * SQS);
                    decommon_r <= e2 / 2 - SQS;
                else
                    sq_rad_r   <= shift_left(resize(op_a.mant, 56), 2 * SQS + 1);
                    decommon_r <= (e2 - 1) / 2 - SQS;
                end if;
                sq_rem_r  <= (others => '0');
                sq_root_r <= (others => '0');
            end if;
        end if;
    end process SQRT_SEQ;

    -- === Result before rounding ===
    -- Collects the sum, quotient or root
    COLLECT_SEQ: process(clk)
        variable sum : sum_t;
    begin
        if rising_edge(clk) then
            if resetn = '1' then
                case state is
                    when S_UNPACK =>
                        if op_lat = OP_FDIV then
                            rsign_r <= div_sign;
                        end if;

                    -- Align the addend and add it
                    when S_ALIGN =>
                        sum := align_add(prod48_r, pexp_r, prod_sign_r, ad_r, add_sign_r);
                        acc_r     <= sum.acc;
                        ecommon_r <= sum.e_common;
                        rsign_r   <= sum.sign;
                        stky_r    <= sum.sticky;
                        zero_r    <= sum.is_zero;
                        zsign_r   <= to_sl(rm_lat = RM_RDN);

                    when S_DIVI =>
                        if iter_cnt = 1 then
                            acc_r     <= resize(dquot_next, 128);
                            ecommon_r <= ua_r.exp - ub_r.exp - NQ;
                            stky_r    <= to_sl(drem_next /= 0);
                            zero_r    <= false;
                        end if;

                    when S_SQRTI =>
                        if iter_cnt = 1 then
                            acc_r     <= resize(sq_root_next, 128);
                            ecommon_r <= decommon_r;
                            rsign_r   <= '0';
                            stky_r    <= to_sl(sq_rem_next /= 0);
                            zero_r    <= false;
                        end if;

                    when others =>
                        null;
                end case;
            end if;
        end if;
    end process COLLECT_SEQ;

    -- Normalizes a nonzero result for rounding
    NORMALIZE_SEQ: process(clk)
        variable nrm : norm_t;
    begin
        if rising_edge(clk) then
            if resetn = '1' and state = S_NORM and not zero_r then
                nrm       := normalize(acc_r, ecommon_r, stky_r);
                sig_r     <= nrm.sig;
                eunb_r    <= nrm.exp;
                nsticky_r <= nrm.sticky;
                fsign_r   <= rsign_r;
            end if;
        end if;
    end process NORMALIZE_SEQ;
end rtl;
