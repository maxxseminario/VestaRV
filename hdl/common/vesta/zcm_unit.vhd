-- VestaRV: sequencer of the Zcmp and Zcmt instructions
-- Steps cm.push, cm.pop and the register moves through their list, and computes the addresses of cm.jt.
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.NUMERIC_STD.all;
use work.constants.all;
use work.vesta_pkg.all;

entity zcm_unit is
    port (
        clk_cpu        : in  std_logic;
        resetn         : in  std_logic;

        -- Core state
        current_state  : in  cpu_state;
        next_state     : in  cpu_state;

        -- Instruction, stack pointer and jump table base
        funct3         : in  std_logic_vector(2 downto 0);
        zcm_instr      : in  std_logic_vector(15 downto 0);
        stack_pointer  : in  std_logic_vector(31 downto 0);
        jvt_value      : in  std_logic_vector(31 downto 0);

        -- Progress and kind, for the next state
        zcm_last       : out std_logic;
        zcm_is_popret  : out std_logic;
        zcm_is_popretz : out std_logic;

        -- Memory, final stack and jump-table addresses
        zcm_mem_addr   : out std_logic_vector(31 downto 0);
        zcm_final_sp   : out std_logic_vector(31 downto 0);
        zcm_jt_addr    : out std_logic_vector(31 downto 0);
        zcm_jt_link    : out std_logic;

        -- Register file and writeback overrides
        zcm_rs_sel     : out std_logic;
        zcm_rs_addr    : out std_logic_vector(4 downto 0);
        zcm_rd_sel     : out std_logic;
        zcm_rd_addr    : out std_logic_vector(4 downto 0);
        zcm_move_sel   : out std_logic;
        zcm_loadwb_sel : out std_logic
    );
end entity zcm_unit;

architecture behave of zcm_unit is
    -- === Signal declarations ===
    -- Latched instruction, position in the list and decoded kind
    signal zcm_subop_r      : std_logic_vector(2 downto 0);
    signal zcm_i16_r        : std_logic_vector(15 downto 0);
    signal zcm_idx          : integer range 0 to 12;
    signal zcm_rlist        : std_logic_vector(3 downto 0);
    signal zcm_index        : std_logic_vector(7 downto 0);
    signal zcm_nregs_val    : integer range 1 to 13;
    signal zcm_stackadj_val : integer range 0 to 112;
    signal zcm_sp0          : std_logic_vector(31 downto 0);
    signal zcm_high_addr    : std_logic_vector(31 downto 0);
    signal zcm_is_push      : std_logic;
    signal zcm_is_popfam    : std_logic;
    signal zcm_is_mvsa      : std_logic;
    signal zcm_is_mva       : std_logic;
    signal zcm_reg_idx      : std_logic_vector(4 downto 0);

    -- === Functions ===
    -- Register at a position in the push and pop list
    function zcm_reg_at(p : integer) return std_logic_vector is
    begin
        case p is
            when 0      => return "00001";
            when 1      => return "01000";
            when 2      => return "01001";
            when others => return std_logic_vector(to_unsigned(15 + p, 5));
        end case;
    end function;

    -- Register number of a compressed s-register field
    function zcm_sreg_x(s : std_logic_vector(2 downto 0)) return std_logic_vector is
        variable si : integer;
    begin
        si := to_integer(unsigned(s));
        if si < 2 then
            return std_logic_vector(to_unsigned(8 + si, 5));
        else
            return std_logic_vector(to_unsigned(16 + si, 5));
        end if;
    end function;

    -- Number of registers in the list
    function zcm_nregs(rlist : std_logic_vector(3 downto 0)) return integer is
        variable r : integer;
    begin
        r := to_integer(unsigned(rlist));
        if r = 15 then
            return 13;
        elsif r < 4 then
            return 1;
        else
            return r - 3;
        end if;
    end function;

    -- Stack space for the list plus the extra amount
    function zcm_stackadj(
        rlist : std_logic_vector(3 downto 0);
        spimm : std_logic_vector(1 downto 0)) return integer is
        variable r    : integer;
        variable base : integer;
    begin
        r := to_integer(unsigned(rlist));
        if r <= 7 then
            base := 16;
        elsif r <= 11 then
            base := 32;
        elsif r <= 14 then
            base := 48;
        else
            base := 64;
        end if;
        return base + to_integer(unsigned(spimm)) * 16;
    end function;
begin
    -- === Sequence ===
    -- Latches the instruction and steps through the list
    zcm_seq_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            zcm_subop_r <= (others => '0');
            zcm_i16_r <= (others => '0');
            zcm_sp0 <= (others => '0');
            zcm_idx <= 0;
        elsif rising_edge(clk_cpu) then
            if current_state = EXECUTE and (next_state = ZCM_PUSH_ST or next_state = ZCM_POP_LD or
                                            next_state = ZCM_MV1 or next_state = ZCM_JT_LD) then
                zcm_subop_r <= funct3;
                zcm_i16_r <= zcm_instr;
                zcm_sp0 <= stack_pointer;
                zcm_idx <= 0;
            elsif (current_state = ZCM_PUSH_GAP or current_state = ZCM_POP_WB) and zcm_last = '0' then
                zcm_idx <= zcm_idx + 1;
            end if;
        end if;
    end process;

    -- === Decode and addresses ===
    -- Fields and kind of the instruction
    zcm_rlist <= zcm_i16_r(7 downto 4);
    zcm_index <= zcm_i16_r(9 downto 2);
    zcm_nregs_val    <= zcm_nregs(zcm_rlist);
    zcm_stackadj_val <= zcm_stackadj(zcm_rlist, zcm_i16_r(3 downto 2));
    zcm_last         <= '1' when zcm_idx = zcm_nregs_val - 1 else '0';
    zcm_is_push    <= '1' when zcm_subop_r = ZCM_SUB_PUSH else '0';
    zcm_is_popretz <= '1' when zcm_subop_r = ZCM_SUB_POPRETZ else '0';
    zcm_is_popret  <= '1' when zcm_subop_r = ZCM_SUB_POPRET or zcm_subop_r = ZCM_SUB_POPRETZ else '0';
    zcm_is_popfam  <= '1' when zcm_subop_r = ZCM_SUB_POP or zcm_is_popret = '1' else '0';
    zcm_is_mvsa    <= '1' when zcm_subop_r = ZCM_SUB_MVSA01 else '0';
    zcm_is_mva     <= '1' when zcm_subop_r = ZCM_SUB_MVA01S else '0';
    zcm_reg_idx    <= zcm_reg_at(zcm_idx);

    -- Memory, final stack and jump-table addresses
    zcm_high_addr <= std_logic_vector(unsigned(zcm_sp0) + to_unsigned(zcm_stackadj_val, 32))
                         when zcm_is_popfam = '1' else
                     zcm_sp0;
    zcm_mem_addr  <= std_logic_vector(unsigned(zcm_high_addr) - to_unsigned(4 * (zcm_nregs_val - zcm_idx), 32));
    zcm_final_sp  <= std_logic_vector(unsigned(zcm_sp0) - to_unsigned(zcm_stackadj_val, 32)) when zcm_is_push = '1' else
                     std_logic_vector(unsigned(zcm_sp0) + to_unsigned(zcm_stackadj_val, 32));
    zcm_jt_link   <= '1' when unsigned(zcm_index) >= 32 else '0';
    zcm_jt_addr   <= std_logic_vector(unsigned(jvt_value) + to_unsigned(to_integer(unsigned(zcm_index)) * 4, 32));

    -- === Register file and writeback ===
    -- Registers to read and write in place of the decoded ones
    zcm_rs_sel <= '1' when current_state = ZCM_PUSH_ST or current_state = ZCM_RET or current_state = ZCM_A0Z or
                           current_state = ZCM_MV1 or current_state = ZCM_MV2 else '0';
    zcm_rs_addr <= zcm_reg_idx                       when current_state = ZCM_PUSH_ST else
                   "00001"                           when current_state = ZCM_RET else
                   "01010"                           when current_state = ZCM_MV1 and zcm_is_mvsa = '1' else
                   zcm_sreg_x(zcm_i16_r(9 downto 7)) when current_state = ZCM_MV1 and zcm_is_mva = '1' else
                   "01011"                           when current_state = ZCM_MV2 and zcm_is_mvsa = '1' else
                   zcm_sreg_x(zcm_i16_r(4 downto 2)) when current_state = ZCM_MV2 and zcm_is_mva = '1' else
                   "00000";
    zcm_rd_sel <= '1' when current_state = ZCM_POP_WB or current_state = ZCM_A0Z or current_state = ZCM_MV1 or
                           current_state = ZCM_MV2 or current_state = ZCM_JT_WB else '0';
    zcm_rd_addr <= zcm_reg_idx                       when current_state = ZCM_POP_WB else
                   "01010"                           when current_state = ZCM_A0Z else
                   "00001"                           when current_state = ZCM_JT_WB else
                   zcm_sreg_x(zcm_i16_r(9 downto 7)) when current_state = ZCM_MV1 and zcm_is_mvsa = '1' else
                   "01010"                           when current_state = ZCM_MV1 and zcm_is_mva = '1' else
                   zcm_sreg_x(zcm_i16_r(4 downto 2)) when current_state = ZCM_MV2 and zcm_is_mvsa = '1' else
                   "01011"                           when current_state = ZCM_MV2 and zcm_is_mva = '1' else
                   "00000";

    -- What is written back
    zcm_move_sel   <= '1' when current_state = ZCM_A0Z or current_state = ZCM_MV1 or current_state = ZCM_MV2 else '0';
    zcm_loadwb_sel <= '1' when current_state = ZCM_POP_WB else '0';
end architecture behave;