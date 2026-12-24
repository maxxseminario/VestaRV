-- VestaRV: restoring divider for signed and unsigned quotient and remainder
-- One bit per clock: XLEN+2 cycles from start to complete.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity div is
    port (
        resetn     : in  std_logic;
        clk        : in  std_logic;
        start      : in  std_logic;
        a          : in  std_logic_vector(XLEN-1 downto 0);
        b          : in  std_logic_vector(XLEN-1 downto 0);
        sel_signed : in  std_logic;
        sel_rem    : in  std_logic;
        result     : out std_logic_vector(XLEN-1 downto 0);
        complete   : out std_logic;
        rdy        : out std_logic
    );
end entity div;

architecture rtl of div is
    -- === Types and signals ===
    -- Divider states
    type state_t is (
        IDLE,
        WORK,
        COMPLETED
    );
    signal state : state_t;

    -- Operands of an unsigned divide
    signal N_u : unsigned(XLEN-1 downto 0);
    signal D_u : unsigned(XLEN-1 downto 0);
    -- Magnitudes stay unsigned: abs(INT_MIN) is 2**31, which a signed compare reads as negative.
    signal N_Abs : unsigned(XLEN-1 downto 0);
    signal D_Abs : unsigned(XLEN-1 downto 0);

    -- Partial quotients and remainders
    signal Q          : unsigned(XLEN-1 downto 0);
    signal R          : unsigned(XLEN-1 downto 0);
    signal Q_unsigned : unsigned(XLEN-1 downto 0);
    signal R_unsigned : unsigned(XLEN-1 downto 0);

    -- Progress, result signs and latched operands
    signal cnt        : integer range 0 to XLEN;
    signal neg_result : std_logic;
    signal neg_rem    : std_logic;
    signal start_reg  : std_logic;
    signal a_lat      : std_logic_vector(XLEN-1 downto 0);
    signal b_lat      : std_logic_vector(XLEN-1 downto 0);
    signal overflow   : boolean;

    -- === Constants ===
    -- Patterns of the special cases
    constant ZERO    : std_logic_vector(XLEN-1 downto 0) := (others => '0');
    constant ALLONES : std_logic_vector(XLEN-1 downto 0) := (others => '1');
    constant MININT  : std_logic_vector(XLEN-1 downto 0) := (
        XLEN-1 => '1',
        others => '0'
    );
begin
    -- === Divide loop ===
    -- Ready for a new divide
    rdy <= '1' when resetn = '0' or state = IDLE or state = COMPLETED else '0';

    -- Latches the operands, then resolves the quotient bit by bit
    divide_proc: process(clk, resetn)
        variable rem_v : unsigned(XLEN-1 downto 0);
        variable quo_v : unsigned(XLEN-1 downto 0);

        -- One restoring step: shift in a bit and subtract if it fits
        procedure step(
            num : in unsigned(XLEN-1 downto 0);
            den : in unsigned(XLEN-1 downto 0)) is
        begin
            rem_v := rem_v(XLEN-2 downto 0) & num(cnt);
            if rem_v >= den then
                rem_v := rem_v - den;
                quo_v(cnt) := '1';
            end if;
        end procedure;
    begin
        if resetn = '0' then
            state      <= IDLE;
            N_u        <= (others => '0');
            D_u        <= (others => '0');
            Q          <= (others => '0');
            R          <= (others => '0');
            Q_unsigned <= (others => '0');
            R_unsigned <= (others => '0');
            cnt        <= 0;
            neg_result <= '0';
            neg_rem    <= '0';
            start_reg  <= '0';
            a_lat      <= (others => '0');
            b_lat      <= (others => '0');
            complete   <= '0';
        elsif rising_edge(clk) then
            complete <= '0';
            case state is
                when IDLE =>
                    -- Start on the rising edge of the request
                    if start = '1' and start_reg = '0' then
                        a_lat <= a;
                        b_lat <= b;
                        if sel_signed = '1' then
                            N_Abs      <= unsigned(abs(signed(a)));
                            D_Abs      <= unsigned(abs(signed(b)));
                            neg_result <= a(XLEN-1) xor b(XLEN-1);
                            neg_rem    <= a(XLEN-1);
                        else
                            N_u <= unsigned(a);
                            D_u <= unsigned(b);
                        end if;
                        Q          <= (others => '0');
                        R          <= (others => '0');
                        Q_unsigned <= (others => '0');
                        R_unsigned <= (others => '0');
                        cnt        <= XLEN-1;
                        state      <= WORK;
                    end if;
                    start_reg <= start;
                when WORK =>
                    if sel_signed = '1' then
                        rem_v := R;
                        quo_v := Q;
                        step(N_Abs, D_Abs);
                        R <= rem_v;
                        Q <= quo_v;
                    else
                        rem_v := R_unsigned;
                        quo_v := Q_unsigned;
                        step(N_u, D_u);
                        R_unsigned <= rem_v;
                        Q_unsigned <= quo_v;
                    end if;
                    if cnt = 0 then
                        state    <= COMPLETED;
                        complete <= '1';
                    else
                        cnt <= cnt - 1;
                    end if;
                when COMPLETED =>
                    complete <= '1';
                    state    <= IDLE;
            end case;
        end if;
    end process;

    -- === Result selection ===
    -- Special cases read the latched operands, never the live ports.
    overflow <= sel_signed = '1' and a_lat = MININT and b_lat = ALLONES;

    -- Special cases first, then the sign corrections
    result <= ZERO                          when resetn = '0' else
              a_lat                         when b_lat = ZERO and sel_rem = '1' else
              ALLONES                       when b_lat = ZERO else
              ZERO                          when overflow and sel_rem = '1' else
              MININT                        when overflow else
              std_logic_vector(R_unsigned)  when sel_signed /= '1' and sel_rem = '1' else
              std_logic_vector(Q_unsigned)  when sel_signed /= '1' else
              std_logic_vector(-signed(R))  when sel_rem = '1' and neg_rem = '1' else
              std_logic_vector(R)           when sel_rem = '1' else
              std_logic_vector(-signed(Q))  when neg_result = '1' else
              std_logic_vector(Q);
end rtl;
