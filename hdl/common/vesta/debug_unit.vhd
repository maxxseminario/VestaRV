-- VestaRV: hart-side debug control
-- Decides when to enter Debug Mode (halt request, halt on reset, single step, ebreak) and records why for csr_unit.
library ieee;
use ieee.std_logic_1164.all;

entity debug_unit is
    generic (
        ENABLE_UMODE : boolean := false
    );
    port (
        clk              : in  std_logic;
        clk_cpu          : in  std_logic;
        resetn           : in  std_logic;

        -- Halt requests
        dbg_haltreq      : in  std_logic;
        dbg_resethaltreq : in  std_logic;

        -- Debug mode, privilege and dcsr fields
        debug_mode       : in  std_logic;
        priv_m           : in  std_logic;
        dcsr_ebreakm     : in  std_logic;
        dcsr_ebreaku     : in  std_logic;
        dcsr_step        : in  std_logic;

        -- FSM strobes: ebreak in EXECUTE, about to enter DBG_SV, in DBG_SV, in DBG_RET
        dbg_ebreak       : in  std_logic;
        dbg_dispatch     : in  std_logic;
        dbg_sv_lvl       : in  std_logic;
        dbg_ret_lvl      : in  std_logic;

        -- Halt decisions, cause and CSR strobes
        dbg_halt_take    : out std_logic;
        dbg_ebreak_take  : out std_logic;
        dbg_cause_r      : out std_logic_vector(2 downto 0);
        dbg_entry_we     : out std_logic;
        dbg_ret_we       : out std_logic
    );
end entity debug_unit;

architecture behave of debug_unit is
    -- === Signal declarations ===
    -- Request, step and cause tracking
    signal dbg_haltreq_eff : std_logic;
    signal dbg_req_mask    : std_logic;
    signal dbg_rsthalt_r   : std_logic;
    signal dbg_rst_armed   : std_logic;
    signal dbg_step_armed  : std_logic;
    signal dbg_sv_d        : std_logic;
    signal dbg_ret_d       : std_logic;
    signal dbg_disp_cause  : std_logic_vector(2 downto 0);
begin
    -- === Halt decision ===
    -- When to halt, and whether an ebreak enters Debug Mode
    dbg_haltreq_eff <= dbg_haltreq and not dbg_req_mask;
    dbg_halt_take   <= not debug_mode and (dbg_haltreq_eff or dbg_rsthalt_r or dbg_step_armed);
    dbg_ebreak_take <= '1' when debug_mode = '1' or dcsr_ebreakm = '1' or
                                (ENABLE_UMODE and priv_m = '0' and dcsr_ebreaku = '1') else '0';

    -- Cause of the halt being taken
    dbg_disp_cause <= "001" when dbg_ebreak = '1' and dbg_ebreak_take = '1' else
                      "101" when dbg_rsthalt_r = '1' else
                      "100" when dbg_haltreq_eff = '0' and debug_mode = '0' and dbg_step_armed = '1' else
                      "011";

    -- Holds the cause for csr_unit
    dbg_cause_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            dbg_cause_r <= (others => '0');
        elsif rising_edge(clk_cpu) then
            if dbg_dispatch = '1' then
                dbg_cause_r <= dbg_disp_cause;
            end if;
        end if;
    end process;

    -- === Step and request tracking ===
    -- Arms a single step on the way out of Debug Mode
    dbg_step_proc: process(clk_cpu, resetn)
    begin
        if resetn = '0' then
            dbg_step_armed <= '0';
        elsif rising_edge(clk_cpu) then
            if dbg_ret_lvl = '1' then
                dbg_step_armed <= dcsr_step;
            elsif dbg_dispatch = '1' then
                dbg_step_armed <= '0';
            end if;
        end if;
    end process;

    -- One-shots on the free-running clk, as csr_unit needs.
    dbg_we_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            dbg_sv_d <= '0';
            dbg_ret_d <= '0';
        elsif rising_edge(clk) then
            dbg_sv_d <= dbg_sv_lvl;
            dbg_ret_d <= dbg_ret_lvl;
        end if;
    end process;

    -- Entry and exit strobes for csr_unit
    dbg_entry_we <= dbg_sv_lvl and not dbg_sv_d;
    dbg_ret_we   <= dbg_ret_lvl and not dbg_ret_d;

    -- Ignores a halt request already served until it is released
    dbg_reqmask_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            dbg_req_mask <= '0';
        elsif rising_edge(clk) then
            if dbg_haltreq = '0' then
                dbg_req_mask <= '0';
            elsif dbg_entry_we = '1' then
                dbg_req_mask <= '1';
            end if;
        end if;
    end process;

    -- Samples the halt-on-reset request once after reset
    dbg_rsthalt_proc: process(clk, resetn)
    begin
        if resetn = '0' then
            dbg_rsthalt_r <= '0';
            dbg_rst_armed <= '1';
        elsif rising_edge(clk) then
            if dbg_rst_armed = '1' then
                dbg_rsthalt_r <= dbg_resethaltreq;
                dbg_rst_armed <= '0';
            elsif dbg_entry_we = '1' then
                dbg_rsthalt_r <= '0';
            end if;
        end if;
    end process;
end architecture behave;
