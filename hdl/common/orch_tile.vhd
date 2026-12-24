-- Orchestrator tile: a hart_tile under its own entity name, so hart 0 hardens as a separate macro.
-- The generic and port lists are a physical boundary.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;
use work.MemoryMap.all;

entity orch_tile is
    generic (
        PC_RST_VAL        : std_logic_vector(31 downto 0) := x"00000000";
        SH_AW             : natural := 16;

        -- Instruction set options
        ENABLE_MUL        : boolean := true;
        ENABLE_DIV        : boolean := true;
        ENABLE_ATOMICS    : boolean := true;
        ENABLE_COMPRESSED : boolean := true;
        ENABLE_BITMANIP   : boolean := true;
        ENABLE_IF_AHEAD   : boolean := true;
        ENABLE_ZICOND     : boolean := false;
        ENABLE_ZCB        : boolean := false;
        ENABLE_ZIMOP      : boolean := false;
        ENABLE_ZIHINT     : boolean := false;
        ENABLE_ZIHPM      : boolean := false;
        ENABLE_ZAWRS      : boolean := false;
        ENABLE_ZABHA      : boolean := false;
        ENABLE_ZACAS      : boolean := false;
        ENABLE_ZICBOZ     : boolean := false;
        ENABLE_ZCMP       : boolean := false;
        ENABLE_ZCMT       : boolean := false;
        ENABLE_ZBKB       : boolean := false;
        ENABLE_ZBKC       : boolean := false;
        ENABLE_ZBKX       : boolean := false;
        ENABLE_ZKN        : boolean := false;
        ENABLE_ZFINX      : boolean := false;
        ENABLE_TRAPCSR    : boolean := true;
        ENABLE_UMODE      : boolean := false;
        ENABLE_PMP        : boolean := false;
        PMP_ENTRIES       : integer := 16;

        -- Debug options
        ENABLE_DEBUG      : boolean := true;
        DEBUG_ENTRY_ADDR  : std_logic_vector(31 downto 0) := x"00010780"
    );
    port (
        clk              : in  std_logic;
        resetn           : in  std_logic;
        sleep            : in  std_logic := '0';
        hart_id          : in  std_logic_vector(31 downto 0);

        -- Interrupt levels
        msip_in          : in  std_logic := '0';
        mtip_in          : in  std_logic := '0';
        meip_in          : in  std_logic := '0';

        -- Debug halt control
        dbg_haltreq      : in  std_logic := '0';
        dbg_resethaltreq : in  std_logic := '0';
        dbg_halted       : out std_logic;

        -- Extended flash
        flash_mem_en     : out std_logic;
        flash_clk_mem    : out std_logic;
        flash_mab        : out std_logic_vector(31 downto 0);
        flash_dout       : in  std_logic_vector(31 downto 0) := (others => '0');

        -- Shared-window master
        sh_req           : out std_logic;
        sh_we            : out std_logic_vector(3 downto 0);
        sh_addr          : out std_logic_vector(SH_AW-1 downto 0);
        sh_wdata         : out std_logic_vector(31 downto 0);
        sh_gnt           : in  std_logic := '0';
        sh_done          : in  std_logic := '0';
        sh_rdata         : in  std_logic_vector(31 downto 0) := (others => '0');
        sh_lrsc          : out std_logic_vector(1 downto 0);
        sh_scfail        : in  std_logic := '0';
        sh_resv_valid    : in  std_logic := '1';
        sh_lock          : out std_logic;

        -- TCM power pins
        tcm_pgen         : in  std_logic := '0';
        tcm_retn         : in  std_logic := '1';

        -- Second TCM port, read only
        tcm_ext_req      : in  std_logic := '0';
        tcm_ext_addr     : in  std_logic_vector(10 downto 0) := (others => '0');
        tcm_ext_rdata    : out std_logic_vector(31 downto 0);
        tcm_ext_done     : out std_logic;

        -- Power domain controls
        pd_sleep         : in  std_logic := '0';
        pd_iso_en        : in  std_logic := '0';

        -- Trap flag and register a0
        trap_flag        : out std_logic;
        a0               : out std_logic_vector(31 downto 0)
    );
end entity;

architecture behav of orch_tile is
begin
    -- === Hart tile ===
    -- Same tile as the other harts
    tile: entity work.hart_tile
        generic map (
            PC_RST_VAL        => PC_RST_VAL,
            SH_AW             => SH_AW,

            -- Instruction set options
            ENABLE_MUL        => ENABLE_MUL,
            ENABLE_DIV        => ENABLE_DIV,
            ENABLE_ATOMICS    => ENABLE_ATOMICS,
            ENABLE_COMPRESSED => ENABLE_COMPRESSED,
            ENABLE_BITMANIP   => ENABLE_BITMANIP,
            ENABLE_IF_AHEAD   => ENABLE_IF_AHEAD,
            ENABLE_ZICOND     => ENABLE_ZICOND,
            ENABLE_ZCB        => ENABLE_ZCB,
            ENABLE_ZIMOP      => ENABLE_ZIMOP,
            ENABLE_ZIHINT     => ENABLE_ZIHINT,
            ENABLE_ZIHPM      => ENABLE_ZIHPM,
            ENABLE_ZAWRS      => ENABLE_ZAWRS,
            ENABLE_ZABHA      => ENABLE_ZABHA,
            ENABLE_ZACAS      => ENABLE_ZACAS,
            ENABLE_ZICBOZ     => ENABLE_ZICBOZ,
            ENABLE_ZCMP       => ENABLE_ZCMP,
            ENABLE_ZCMT       => ENABLE_ZCMT,
            ENABLE_ZBKB       => ENABLE_ZBKB,
            ENABLE_ZBKC       => ENABLE_ZBKC,
            ENABLE_ZBKX       => ENABLE_ZBKX,
            ENABLE_ZKN        => ENABLE_ZKN,
            ENABLE_ZFINX      => ENABLE_ZFINX,
            ENABLE_TRAPCSR    => ENABLE_TRAPCSR,
            ENABLE_UMODE      => ENABLE_UMODE,
            ENABLE_PMP        => ENABLE_PMP,
            PMP_ENTRIES       => PMP_ENTRIES,

            -- Debug options
            ENABLE_DEBUG      => ENABLE_DEBUG,
            DEBUG_ENTRY_ADDR  => DEBUG_ENTRY_ADDR
        )
        port map (
            clk              => clk,
            resetn           => resetn,
            sleep            => sleep,
            hart_id          => hart_id,

            -- Interrupt levels
            msip_in          => msip_in,
            mtip_in          => mtip_in,
            meip_in          => meip_in,

            -- Debug halt control
            dbg_haltreq      => dbg_haltreq,
            dbg_resethaltreq => dbg_resethaltreq,
            dbg_halted       => dbg_halted,

            -- Extended flash
            flash_mem_en     => flash_mem_en,
            flash_clk_mem    => flash_clk_mem,
            flash_mab        => flash_mab,
            flash_dout       => flash_dout,

            -- Shared-window master
            sh_req           => sh_req,
            sh_we            => sh_we,
            sh_addr          => sh_addr,
            sh_wdata         => sh_wdata,
            sh_gnt           => sh_gnt,
            sh_done          => sh_done,
            sh_rdata         => sh_rdata,
            sh_lrsc          => sh_lrsc,
            sh_scfail        => sh_scfail,
            sh_resv_valid    => sh_resv_valid,
            sh_lock          => sh_lock,

            -- TCM power pins
            tcm_pgen         => tcm_pgen,
            tcm_retn         => tcm_retn,

            -- Second TCM port, read only
            tcm_ext_req      => tcm_ext_req,
            tcm_ext_addr     => tcm_ext_addr,
            tcm_ext_rdata    => tcm_ext_rdata,
            tcm_ext_done     => tcm_ext_done,

            -- Power domain controls
            pd_sleep         => pd_sleep,
            pd_iso_en        => pd_iso_en,

            -- Trap flag and register a0
            trap_flag        => trap_flag,
            a0               => a0
        );
end architecture;
