-- VestaRV: core ALU
-- Base integer operations here; each optional extension is a unit of alu_units.vhd, alu_zkn.vhd or div.vhd,
-- built only when isa selects it. maindec assigns the alu_control codes.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity alu is
    generic (
        isa : isa_t
    );
    port (
        resetn          : in  std_logic;
        clk             : in  std_logic;
        a               : in  std_logic_vector(XLEN-1 downto 0);
        b               : in  std_logic_vector(XLEN-1 downto 0);
        alu_control     : in  std_logic_vector(6 downto 0);
        bs              : in  std_logic_vector(1 downto 0);
        div_start       : in  std_logic;
        div_dispatch    : in  std_logic;
        ALU_result      : out std_logic_vector(XLEN-1 downto 0);
        ALU_result_base : out std_logic_vector(XLEN-1 downto 0);
        alu_done        : out std_logic;
        Zero            : out std_logic);
end entity alu;

architecture behav of alu is
    -- === Types and constants ===
    subtype xword is std_logic_vector(XLEN-1 downto 0);

    -- States of the divide handshake
    type alu_state_t is (
        ALU_IDLE,
        ALU_DIV_WAIT,
        ALU_DIV_DONE
    );

    constant ALU_ZERO_X : xword := (others => '0');

    -- === Signal declarations ===
    -- Combined results and divide control
    signal alu_state      : alu_state_t;
    signal ResultSignal   : xword;
    signal MulSignal      : xword;
    signal div_sel_signed : std_logic;
    signal div_sel_rem    : std_logic;
    signal div_result     : xword;
    signal div_complete   : std_logic;
    signal div_rdy        : std_logic;

    -- One result per unit
    signal base_res     : xword;
    signal mul_res      : xword;
    signal div_res      : xword;
    signal minmax_res   : xword;
    signal zicond_res   : xword;
    signal bitmanip_res : xword;
    signal zbb_zbkb_res : xword;
    signal zbkb_res     : xword;
    signal clmul_res    : xword;
    signal zbkx_res     : xword;
    signal zkn_res      : xword;
begin
    -- === Base integer unit ===
    -- Add, subtract, logic, compare and shift
    base: process(
        a,
        b,
        alu_control)
        variable shamt : natural range 0 to XLEN-1;
    begin
        base_res <= (others => '0');
        case alu_control is
            when "0000000" => base_res <= std_logic_vector(unsigned(a) + unsigned(b));
            when "0000001" => base_res <= std_logic_vector(unsigned(a) - unsigned(b));
            when "0000010" => base_res <= a and b;
            when "0000011" => base_res <= a or b;
            when "0000100" => base_res <= a xor b;
            when "0000101" => base_res(0) <= bool2sl(signed(a) < signed(b));
            when "0001001" => base_res(0) <= bool2sl(unsigned(a) < unsigned(b));
            when "0000110" =>
                shamt    := to_integer(unsigned(b(SHAMT_W-1 downto 0)));
                base_res <= std_logic_vector(shift_left(unsigned(a), shamt));
            when "0000111" =>
                shamt    := to_integer(unsigned(b(SHAMT_W-1 downto 0)));
                base_res <= std_logic_vector(shift_right(unsigned(a), shamt));
            when "0001000" =>
                shamt    := to_integer(unsigned(b(SHAMT_W-1 downto 0)));
                base_res <= std_logic_vector(shift_right(signed(a), shamt));
            when "0001010" => base_res <= b;
            when "0001011" => base_res <= a;
            when others    => null;
        end case;
    end process;

    -- === Optional units ===
    -- M: multiplier
    gen_mul: if isa.mul generate
        multiplier: entity work.alu_mul
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => mul_res
            );
    end generate;
    gen_no_mul: if not isa.mul generate mul_res <= (others => '0'); end generate;

    -- Minimum and maximum for AMO and Zbb
    gen_minmax: if isa.atomics or isa.bitmanip generate
        minmax: entity work.alu_minmax
            generic map (
                AMO => isa.atomics,
                ZBB => isa.bitmanip
            )
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => minmax_res
            );
    end generate;
    gen_no_minmax: if not (isa.atomics or isa.bitmanip) generate minmax_res <= (others => '0'); end generate;

    -- Zicond: conditional zero
    gen_zicond: if isa.zicond generate
        zicond: entity work.alu_zicond
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => zicond_res
            );
    end generate;
    gen_no_zicond: if not isa.zicond generate zicond_res <= (others => '0'); end generate;

    -- Zba, Zbs and the Zbb operations that Zbkb lacks
    gen_bitmanip: if isa.bitmanip generate
        bitmanip: entity work.alu_bitmanip
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => bitmanip_res
            );
    end generate;
    gen_no_bitmanip: if not isa.bitmanip generate bitmanip_res <= (others => '0'); end generate;

    -- Operations shared by Zbb and Zbkb
    gen_zbb_zbkb: if isa.bitmanip or isa.zbkb generate
        zbb_zbkb: entity work.alu_zbb_zbkb
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => zbb_zbkb_res
            );
    end generate;
    gen_no_zbb_zbkb: if not (isa.bitmanip or isa.zbkb) generate zbb_zbkb_res <= (others => '0'); end generate;

    -- Zbkb: pack, bit reversal and zip
    gen_zbkb: if isa.zbkb generate
        zbkb: entity work.alu_zbkb
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => zbkb_res
            );
    end generate;
    gen_no_zbkb: if not isa.zbkb generate zbkb_res <= (others => '0'); end generate;

    -- Zbc and Zbkc: carry-less multiply
    gen_clmul: if isa.bitmanip or isa.zbkc generate
        clmul: entity work.alu_clmul
            generic map (CLMULR => isa.bitmanip)
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => clmul_res
            );
    end generate;
    gen_no_clmul: if not (isa.bitmanip or isa.zbkc) generate clmul_res <= (others => '0'); end generate;

    -- Zbkx: crossbar permutation
    gen_zbkx: if isa.zbkx generate
        zbkx: entity work.alu_zbkx
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                result => zbkx_res
            );
    end generate;
    gen_no_zbkx: if not isa.zbkx generate zbkx_res <= (others => '0'); end generate;

    -- Zkn: AES and SHA functions
    gen_zkn: if isa.zkn generate
        zkn: entity work.alu_zkn
            port map (
                a      => a,
                b      => b,
                op     => alu_control,
                bs     => bs,
                result => zkn_res
            );
    end generate;
    gen_no_zkn: if not isa.zkn generate zkn_res <= (others => '0'); end generate;

    -- === Divider ===
    gen_div: if isa.div generate
        -- Tracks a divide from dispatch to result
        fsm: process(clk, resetn)
        begin
            if resetn = '0' then
                alu_state      <= ALU_IDLE;
                div_sel_signed <= '0';
                div_sel_rem    <= '0';
            elsif rising_edge(clk) then
                case alu_state is
                    when ALU_IDLE =>
                        -- Qualify on div_dispatch: alu_control alone can hold a stale divide code.
                        if div_dispatch = '1' and div_rdy = '1' then
                            if alu_control(6 downto 2) = "00100" then
                                div_sel_signed <= not alu_control(0);
                                div_sel_rem    <= alu_control(1);
                            end if;
                            alu_state <= ALU_DIV_WAIT;
                        end if;
                    when ALU_DIV_WAIT =>
                        if div_complete = '1' then
                            alu_state <= ALU_DIV_DONE;
                        end if;
                    when others =>
                        alu_state <= ALU_IDLE;
                end case;
            end if;
        end process;

        -- Iterative divider
        divider: entity work.div
            port map (
                resetn     => resetn,
                clk        => clk,
                start      => div_start,
                a          => a,
                b          => b,
                sel_signed => div_sel_signed,
                sel_rem    => div_sel_rem,
                result     => div_result,
                complete   => div_complete,
                rdy        => div_rdy
            );

        -- Completion, and the result only when a divide finishes
        alu_done <= '1' when alu_state = ALU_IDLE or div_complete = '1' else '0';
        div_res  <= div_result when alu_control(6 downto 2) = "00100" and alu_state /= ALU_IDLE and
                                    div_complete = '1' else (others => '0');
    end generate;

    -- Without a divider, always report done
    gen_no_div: if not isa.div generate
        alu_done <= '1';
        div_res  <= (others => '0');
    end generate;

    -- === Result selection ===
    -- The product joins only at ALU_result: its carry chain does not fit the half-cycle address and Zero paths.
    ResultSignal <= base_res or div_res or minmax_res or zicond_res or bitmanip_res or
                    zbb_zbkb_res or zbkb_res or clmul_res or zbkx_res or zkn_res when resetn /= '0' else
                    (others => '0');
    MulSignal    <= mul_res when resetn = '1' else (others => '0');

    -- Full result, and a copy without the product
    ALU_result      <= ResultSignal or MulSignal;
    ALU_result_base <= ResultSignal;

    -- Zero flag for branches
    checkZero: Zero <= '1' when ResultSignal = ALU_ZERO_X else '0';
end architecture behav;
