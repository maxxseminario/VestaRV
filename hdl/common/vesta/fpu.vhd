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

    constant RM_RNE : std_logic_vector(2 downto 0) := "000";
    constant RM_RTZ : std_logic_vector(2 downto 0) := "001";
    constant RM_RDN : std_logic_vector(2 downto 0) := "010";
    constant RM_RUP : std_logic_vector(2 downto 0) := "011";
    constant RM_RMM : std_logic_vector(2 downto 0) := "100";

    constant ZERO_MAG : std_logic_vector(30 downto 0) := (others => '0');
    constant INF_MAG  : std_logic_vector(30 downto 0) := (30 downto 23 => '1', others => '0');
    constant MAX_MAG  : std_logic_vector(30 downto 0) := (23 => '0', others => '1');
    constant ONE      : std_logic_vector(31 downto 0) := x"3F800000";
    constant QNAN     : std_logic_vector(31 downto 0) := x"7FC00000";
    constant FL_NONE  : std_logic_vector(4 downto 0)  := "00000";
    constant FL_NV    : std_logic_vector(4 downto 0)  := "10000";
    constant FL_DZ    : std_logic_vector(4 downto 0)  := "01000";

    constant NQ   : integer := 27;
    constant SQS  : integer := 14;
    constant SQIT : integer := 28;

    subtype exp_t is integer range -8192 to 8192;

    type unpacked_t is record
        sign    : std_logic;
        exp     : exp_t;
        mant    : unsigned(23 downto 0);
        is_zero : boolean;
        is_inf  : boolean;
        is_nan  : boolean;
        is_snan : boolean;
    end record;

    type round_out_t is record
        packed : std_logic_vector(31 downto 0);
        flags  : std_logic_vector(4 downto 0);
    end record;

    type norm_t is record
        sig    : unsigned(47 downto 0);
        exp    : exp_t;
        sticky : std_logic;
    end record;

    function to_sl(cond : boolean) return std_logic is
    begin
        if cond then
            return '1';
        end if;
        return '0';
    end function;

    function bit_at(v : unsigned; n : integer) return std_logic is
    begin
        for i in 0 to v'high loop
            if i = n then
                return v(i);
            end if;
        end loop;
        return '0';
    end function;

    function any_below(v : unsigned; n : integer) return std_logic is
        variable r : std_logic := '0';
    begin
        for i in 0 to v'high loop
            if i < n and v(i) = '1' then
                r := '1';
            end if;
        end loop;
        return r;
    end function;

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

    function rounds_up(mode : std_logic_vector(2 downto 0); sign, g, s, lsb : std_logic) return boolean is
    begin
        case mode is
            when RM_RNE => return g = '1' and (s = '1' or lsb = '1');
            when RM_RDN => return sign = '1' and (g = '1' or s = '1');
            when RM_RUP => return sign = '0' and (g = '1' or s = '1');
            when RM_RMM => return g = '1';
            when others => return false;
        end case;
    end function;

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

    function normalize(acc : unsigned; e_common : exp_t; sticky_pre : std_logic) return norm_t is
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
    function round_pack(sign : std_logic; exp_unb : exp_t; sig : unsigned(47 downto 0);
                        sticky_in : std_logic; mode : std_logic_vector(2 downto 0)) return round_out_t is
        variable be        : integer := exp_unb + 127;
        variable shift_amt : integer := 24;
        variable mant      : integer;
        variable g, s, nx  : std_logic;
    begin
        if sig = 0 then
            return (packed => sign & ZERO_MAG, flags => FL_NONE);
        end if;
        if be < 1 then
            shift_amt := 25 - be;
            be := 0;
        end if;
        g    := bit_at(sig, shift_amt - 1);
        s    := sticky_in or any_below(sig, shift_amt - 1);
        nx   := g or s;
        mant := to_integer(shift_right(sig, shift_amt));
        if rounds_up(mode, sign, g, s, to_sl(mant mod 2 = 1)) then
            mant := mant + 1;
        end if;
        if mant >= 2**24 then
            mant := mant / 2;
            be := be + 1;
        end if;
        if be = 0 and mant >= 2**23 then
            be := 1;
        end if;
        if be >= 255 then
            if mode = RM_RTZ or (mode = RM_RDN and sign /= '1') or (mode = RM_RUP and sign /= '0') then
                return (packed => sign & MAX_MAG, flags => "00101");
            end if;
            return (packed => sign & INF_MAG, flags => "00101");
        end if;
        return (packed => sign & std_logic_vector(to_unsigned(be, 8)) &
                          std_logic_vector(to_unsigned(mant mod 2**23, 23)),
                flags  => "000" & (to_sl(be = 0) and nx) & nx);
    end function;

    procedure place48(v      : in  unsigned(47 downto 0); pos : in integer;
                      placed : out unsigned(127 downto 0); lost : out std_logic) is
    begin
        if pos >= 0 then
            placed := shift_left(resize(v, 128), pos);
            lost   := '0';
        else
            placed := shift_right(resize(v, 128), -pos);
            lost   := any_below(v, -pos);
        end if;
    end procedure;

    type st_t is (S_IDLE, S_UNPACK, S_MUL, S_ALIGN, S_DIVI, S_SQRTI, S_CVT, S_NORM, S_ROUND, S_DONE);
    signal state                   : st_t;
    signal start_reg               : std_logic;
    signal a_lat, b_lat, c_lat     : std_logic_vector(31 downto 0);
    signal op_lat                  : std_logic_vector(3 downto 0);
    signal rm_lat                  : std_logic_vector(2 downto 0);
    signal done_r                  : std_logic;
    signal result_r                : std_logic_vector(31 downto 0);
    signal flags_r                 : std_logic_vector(4 downto 0);
    signal m1_r, m2_r, ad_r        : unpacked_t;
    signal prod_sign_r, add_sign_r : std_logic;
    signal prod48_r                : unsigned(47 downto 0);
    signal pexp_r                  : exp_t;
    signal acc_r                   : unsigned(127 downto 0);
    signal ecommon_r               : exp_t;
    signal rsign_r                 : std_logic;
    signal stky_r                  : std_logic;
    signal zero_r                  : boolean;
    signal zsign_r                 : std_logic;
    signal sig_r                   : unsigned(47 downto 0);
    signal eunb_r                  : exp_t;
    signal nsticky_r               : std_logic;
    signal fsign_r                 : std_logic;
    signal ua_r, ub_r              : unpacked_t;
    signal drem_r                  : unsigned(26 downto 0);
    signal dquot_r                 : unsigned(31 downto 0);
    signal sq_rad_r                : unsigned(55 downto 0);
    signal sq_rem_r                : unsigned(29 downto 0);
    signal sq_root_r               : unsigned(27 downto 0);
    signal iter_cnt                : integer range 0 to 63;
    signal decommon_r              : exp_t;
begin
    fpu_done  <= done_r;
    fp_result <= result_r;
    fp_flags  <= flags_r;

    process(clk, resetn)
        variable raw_b, raw_add                  : std_logic_vector(31 downto 0);
        variable m1, m2, ad                      : unpacked_t;
        variable ps, as, rs                      : std_logic;
        variable inv0inf                         : boolean;
        variable e_c, e_common                   : exp_t;
        variable e2                              : integer;
        variable pplaced, cplaced, big, small    : unsigned(127 downto 0);
        variable accv                            : unsigned(127 downto 0);
        variable plost, clost, big_lost, stpre   : std_logic;
        variable small_lost                      : std_logic;
        variable nrm                             : norm_t;
        variable ro                              : round_out_t;
        variable remv                            : unsigned(26 downto 0);
        variable quotv                           : unsigned(31 downto 0);
        variable sqrem, testv                    : unsigned(29 downto 0);
        variable sqroot                          : unsigned(27 downto 0);
        variable is_signed, neg                  : boolean;
        variable ival                            : unsigned(31 downto 0);
        variable mag, limit                      : unsigned(63 downto 0);
        variable g, s                            : std_logic;

        procedure finish(value : in std_logic_vector(31 downto 0); flags : in std_logic_vector(4 downto 0)) is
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
                when S_IDLE =>
                    if fpu_start = '1' and start_reg = '0' then
                        a_lat  <= fp_a;
                        b_lat  <= fp_b;
                        c_lat  <= fp_c;
                        op_lat <= fp_op;
                        rm_lat <= rm;
                        state  <= S_UNPACK;
                    end if;

                when S_UNPACK =>
                    -- fadd/fsub run as a*1+b, fmul as a*b+0.
                    raw_b   := b_lat;
                    raw_add := c_lat;
                    if op_lat = OP_FADD or op_lat = OP_FSUB then
                        raw_b   := ONE;
                        raw_add := b_lat;
                    elsif op_lat = OP_FMUL then
                        raw_add := (others => '0');
                    end if;
                    m1 := unpack(a_lat);
                    m2 := unpack(raw_b);
                    ad := unpack(raw_add);

                    case op_lat is
                        when OP_FADD | OP_FSUB | OP_FMUL |
                             OP_FMADD | OP_FMSUB | OP_FNMSUB | OP_FNMADD =>
                            ps := m1.sign xor m2.sign xor to_sl(op_lat = OP_FNMSUB or op_lat = OP_FNMADD);
                            as := ad.sign xor to_sl(op_lat = OP_FSUB or op_lat = OP_FMSUB or op_lat = OP_FNMADD);
                            inv0inf     := (m1.is_zero and m2.is_inf) or (m1.is_inf and m2.is_zero);
                            m1_r        <= m1;
                            m2_r        <= m2;
                            ad_r        <= ad;
                            prod_sign_r <= ps;
                            add_sign_r  <= as;
                            if m1.is_nan or m2.is_nan or ad.is_nan or inv0inf then
                                finish(QNAN, to_sl(m1.is_snan or m2.is_snan or ad.is_snan or inv0inf) & "0000");
                            elsif m1.is_inf or m2.is_inf then
                                if ad.is_inf and as /= ps then
                                    finish(QNAN, FL_NV);
                                else
                                    finish(ps & INF_MAG, FL_NONE);
                                end if;
                            elsif ad.is_inf then
                                finish(as & INF_MAG, FL_NONE);
                            elsif m1.is_zero or m2.is_zero then
                                if op_lat = OP_FMUL then
                                    finish(ps & ZERO_MAG, FL_NONE);
                                elsif not ad.is_zero then
                                    finish(as & raw_add(30 downto 0), FL_NONE);
                                elsif ps = as then
                                    finish(ps & ZERO_MAG, FL_NONE);
                                else
                                    finish(to_sl(rm_lat = RM_RDN) & ZERO_MAG, FL_NONE);
                                end if;
                            else
                                state <= S_MUL;
                            end if;

                        when OP_FDIV =>
                            rs      := m1.sign xor m2.sign;
                            ua_r    <= m1;
                            ub_r    <= m2;
                            rsign_r <= rs;
                            if m1.is_nan or m2.is_nan then
                                finish(QNAN, to_sl(m1.is_snan or m2.is_snan) & "0000");
                            elsif (m1.is_inf and m2.is_inf) or (m1.is_zero and m2.is_zero) then
                                finish(QNAN, FL_NV);
                            elsif m1.is_inf then
                                finish(rs & INF_MAG, FL_NONE);
                            elsif m2.is_zero then
                                finish(rs & INF_MAG, FL_DZ);
                            elsif m2.is_inf or m1.is_zero then
                                finish(rs & ZERO_MAG, FL_NONE);
                            else
                                if m1.mant >= m2.mant then
                                    drem_r  <= resize(m1.mant - m2.mant, 27);
                                    dquot_r <= to_unsigned(1, 32);
                                else
                                    drem_r  <= resize(m1.mant, 27);
                                    dquot_r <= (others => '0');
                                end if;
                                iter_cnt <= NQ;
                                state    <= S_DIVI;
                            end if;

                        when OP_FSQRT =>
                            ua_r <= m1;
                            if m1.is_nan then
                                finish(QNAN, to_sl(m1.is_snan) & "0000");
                            elsif m1.is_zero then
                                finish(m1.sign & ZERO_MAG, FL_NONE);
                            elsif m1.sign = '1' then
                                finish(QNAN, FL_NV);
                            elsif m1.is_inf then
                                finish('0' & INF_MAG, FL_NONE);
                            else
                                e2 := m1.exp - 23;
                                if e2 mod 2 = 0 then
                                    sq_rad_r   <= shift_left(resize(m1.mant, 56), 2 * SQS);
                                    decommon_r <= e2 / 2 - SQS;
                                else
                                    sq_rad_r   <= shift_left(resize(m1.mant, 56), 2 * SQS + 1);
                                    decommon_r <= (e2 - 1) / 2 - SQS;
                                end if;
                                sq_rem_r  <= (others => '0');
                                sq_root_r <= (others => '0');
                                iter_cnt  <= SQIT;
                                state     <= S_SQRTI;
                            end if;

                        when OP_FCVT_W_S | OP_FCVT_WU_S | OP_FCVT_S_W | OP_FCVT_S_WU =>
                            state <= S_CVT;

                        when others =>
                            finish(x"00000000", FL_NONE);
                    end case;

                when S_MUL =>
                    prod48_r <= m1_r.mant * m2_r.mant;
                    pexp_r   <= m1_r.exp + m2_r.exp - 46;
                    state    <= S_ALIGN;

                when S_ALIGN =>
                    e_c := ad_r.exp - 23;
                    if ad_r.is_zero then
                        e_c := pexp_r - 200;
                    end if;
                    if pexp_r >= e_c then
                        e_common := pexp_r - 78;
                    else
                        e_common := e_c - 78;
                    end if;
                    place48(prod48_r, pexp_r - e_common, pplaced, plost);
                    place48(resize(ad_r.mant, 48), e_c - e_common, cplaced, clost);

                    if pplaced >= cplaced then
                        big        := pplaced;
                        small      := cplaced;
                        big_lost   := plost;
                        small_lost := clost;
                        rs         := prod_sign_r;
                    else
                        big        := cplaced;
                        small      := pplaced;
                        big_lost   := clost;
                        small_lost := plost;
                        rs         := add_sign_r;
                    end if;
                    if prod_sign_r = add_sign_r then
                        accv   := pplaced + cplaced;
                        stpre  := plost or clost;
                        zero_r <= accv = 0;
                    else
                        -- Bits lost from the subtrahend borrow one unit and leave the remainder sticky.
                        if small_lost = '1' then
                            accv := big - small - 1;
                        else
                            accv := big - small;
                        end if;
                        stpre  := small_lost or big_lost;
                        zero_r <= accv = 0 and stpre = '0';
                    end if;
                    acc_r     <= accv;
                    ecommon_r <= e_common;
                    rsign_r   <= rs;
                    stky_r    <= stpre;
                    zsign_r   <= to_sl(rm_lat = RM_RDN);
                    state     <= S_NORM;

                when S_DIVI =>
                    remv  := shift_left(drem_r, 1);
                    quotv := shift_left(dquot_r, 1);
                    if remv >= resize(ub_r.mant, 27) then
                        remv := remv - resize(ub_r.mant, 27);
                        quotv(0) := '1';
                    end if;
                    drem_r  <= remv;
                    dquot_r <= quotv;
                    if iter_cnt = 1 then
                        acc_r     <= resize(quotv, 128);
                        ecommon_r <= ua_r.exp - ub_r.exp - NQ;
                        stky_r    <= to_sl(remv /= 0);
                        zero_r    <= false;
                        state     <= S_NORM;
                    else
                        iter_cnt <= iter_cnt - 1;
                    end if;

                when S_SQRTI =>
                    sqrem  := sq_rem_r(27 downto 0) & sq_rad_r(55 downto 54);
                    sqroot := shift_left(sq_root_r, 1);
                    testv  := resize(sqroot & '1', 30);
                    if sqrem >= testv then
                        sqrem := sqrem - testv;
                        sqroot(0) := '1';
                    end if;
                    sq_rem_r  <= sqrem;
                    sq_root_r <= sqroot;
                    sq_rad_r  <= shift_left(sq_rad_r, 2);
                    if iter_cnt = 1 then
                        acc_r     <= resize(sqroot, 128);
                        ecommon_r <= decommon_r;
                        rsign_r   <= '0';
                        stky_r    <= to_sl(sqrem /= 0);
                        zero_r    <= false;
                        state     <= S_NORM;
                    else
                        iter_cnt <= iter_cnt - 1;
                    end if;

                when S_NORM =>
                    if zero_r then
                        finish(zsign_r & ZERO_MAG, FL_NONE);
                    else
                        nrm       := normalize(acc_r, ecommon_r, stky_r);
                        sig_r     <= nrm.sig;
                        eunb_r    <= nrm.exp;
                        nsticky_r <= nrm.sticky;
                        fsign_r   <= rsign_r;
                        state     <= S_ROUND;
                    end if;

                when S_ROUND =>
                    ro := round_pack(fsign_r, eunb_r, sig_r, nsticky_r, rm_lat);
                    finish(ro.packed, ro.flags);

                when S_CVT =>
                    if op_lat = OP_FCVT_S_W or op_lat = OP_FCVT_S_WU then
                        neg  := op_lat = OP_FCVT_S_W and a_lat(31) = '1';
                        ival := unsigned(a_lat);
                        if neg then
                            ival := 0 - ival;
                        end if;
                        nrm := normalize(resize(ival, 48), 0, '0');
                        ro  := round_pack(to_sl(neg), nrm.exp, nrm.sig, '0', rm_lat);
                        finish(ro.packed, ro.flags);
                    else
                        is_signed := op_lat = OP_FCVT_W_S;
                        m1  := unpack(a_lat);
                        neg := m1.sign = '1' and not m1.is_nan;
                        g   := '0';
                        s   := '0';
                        if m1.exp > 63 then
                            mag := (others => '1');
                        elsif m1.exp >= 23 then
                            mag := shift_left(resize(m1.mant, 64), m1.exp - 23);
                        else
                            mag := shift_right(resize(m1.mant, 64), 23 - m1.exp);
                            g   := bit_at(m1.mant, 22 - m1.exp);
                            s   := any_below(m1.mant, 22 - m1.exp);
                        end if;
                        if rounds_up(rm_lat, m1.sign, g, s, mag(0)) then
                            mag := mag + 1;
                        end if;

                        -- An out-of-range value, infinity or NaN saturates to the limit itself.
                        limit := (others => '0');
                        if is_signed then
                            limit(30 downto 0) := (others => not to_sl(neg));
                            limit(31)          := to_sl(neg);
                        elsif not neg then
                            limit(31 downto 0) := (others => '1');
                        end if;
                        if mag > limit then
                            finish(std_logic_vector(limit(31 downto 0)), FL_NV);
                        elsif neg then
                            finish(std_logic_vector(0 - mag(31 downto 0)), "0000" & (g or s));
                        else
                            finish(std_logic_vector(mag(31 downto 0)), "0000" & (g or s));
                        end if;
                    end if;

                when others =>
                    state <= S_IDLE;
            end case;
        end if;
    end process;
end rtl;
