-- One hart: a vesta core, its address decoder and its private TCM; everything else goes out through the shared-window
-- master port.
-- Every hart is the same netlist, one hardened macro: instances differ only in wiring, so the generic and port lists
-- are a physical boundary.
-- The tile edge is registered on the free-running clk, and the TCM has a second, read-only slave port.

library ieee;
use ieee.std_logic_1164.all;
use work.constants.all;
use work.MemoryMap.all;

entity hart_tile is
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

architecture behav of hart_tile is
    -- === Core component ===
    component vesta
        generic (
            PC_RST_VAL        : std_logic_vector(31 downto 0);
            NUM_IRQS          : natural;
            ENABLE_MUL        : boolean := true;
            ENABLE_DIV        : boolean := true;
            ENABLE_ATOMICS    : boolean := true;
            ENABLE_COMPRESSED : boolean := true;
            ENABLE_BITMANIP   : boolean := true;
            ENABLE_IF_AHEAD   : boolean := false;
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
            ENABLE_TRAPCSR    : boolean := false;
            ENABLE_UMODE      : boolean := false;
            ENABLE_PMP        : boolean := false;
            PMP_ENTRIES       : integer := 16;
            ENABLE_DEBUG      : boolean := false;
            DEBUG_ENTRY_ADDR  : std_logic_vector(31 downto 0) := x"00010780"
        );
        port (
            clk              : in  std_logic;
            resetn           : in  std_logic;
            sleep            : in  std_logic;
            clk_cpu          : out std_logic;
            hart_id          : in  std_logic_vector(31 downto 0);
            data_addr        : out std_logic_vector(31 downto 0);
            wen              : out std_logic_vector(3 downto 0);
            write_data       : out std_logic_vector(31 downto 0);
            read_data        : in  std_logic_vector(31 downto 0);
            mask             : in  std_logic_vector(1 downto 0);
            mem_ready        : in  std_logic := '1';
            lr_sc_bus        : out std_logic_vector(1 downto 0);
            sc_fail_ext      : in  std_logic := '0';
            resv_valid_ext   : in  std_logic := '1';
            amo_lock         : out std_logic;
            irq_vector       : in  std_logic_vector(NUM_IRQS-1 downto 0);
            irq_priority     : in  std_logic_vector(NUM_IRQS-1 downto 0);
            irq_en           : in  std_logic_vector(NUM_IRQS-1 downto 0);
            irq_recursion_en : in  std_logic;
            isr_ret          : out std_logic;
            dbg_haltreq      : in  std_logic := '0';
            dbg_resethaltreq : in  std_logic := '0';
            dbg_halted       : out std_logic;
            trap_flag        : out std_logic;
            a0               : out std_logic_vector(31 downto 0)
        );
    end component;

    -- === Constants ===
    -- Zero fields for the address decode
    constant SH_WIN_ZERO : std_logic_vector(31 downto SH_AW+2) := (others => '0');
    constant SH_TCM_ZERO : std_logic_vector(SH_AW+1 downto 16) := (others => '0');

    -- Interrupts enabled in the tile
    constant TILE_IRQ_EN  : std_logic_vector(NUM_IRQS-1 downto 0) := (
        IRQB_EXT_MEIP | IRQB_CLINT_MSIP | IRQB_CLINT_MTIP => '1',
        others                                            => '0'
    );
    constant TILE_IRQ_PRI : std_logic_vector(NUM_IRQS-1 downto 0) := (others => '0');

    -- === Signal declarations ===
    -- Reset of everything in the tile, released by a flop of the tile
    signal rst_meta : std_logic;
    signal rst_n    : std_logic;

    -- Core interrupt lines
    signal tile_irq_vec : std_logic_vector(NUM_IRQS-1 downto 0);

    -- Core reset
    signal boot_fetched : std_logic := '0';
    signal resetn_core  : std_logic;

    -- Core bus
    signal clk_cpu    : std_logic;
    signal data_addr  : std_logic_vector(31 downto 0);
    signal wen_re     : std_logic_vector(3 downto 0);
    signal write_word : std_logic_vector(31 downto 0);
    signal read_data  : std_logic_vector(31 downto 0);
    signal mask       : std_logic_vector(1 downto 0);

    -- TCM access from the address decoder
    signal write_data  : std_logic_vector(31 downto 0);
    signal mem_addr    : std_logic_vector(11 downto 0);
    signal wen_fe      : std_logic_vector(3 downto 0);
    signal GWEN        : std_logic;
    signal mem_en      : std_logic_vector(2 downto 0);
    signal clk_mem     : std_logic_vector(2 downto 0);
    signal mem_dout    : word_array(0 to 2);

    -- Shared-window handshake
    signal sh_sel         : std_logic;
    signal sh_dphase      : std_logic := '0';
    signal sh_acked       : std_logic := '0';
    signal sh_acked_we    : std_logic_vector(3 downto 0) := (others => '0');
    signal sh_acked_addr  : std_logic_vector(SH_AW-1 downto 0) := (others => '0');
    signal sh_ack_ok      : std_logic;
    signal sh_we_lanes    : std_logic_vector(3 downto 0);
    signal sh_rdata_reg   : std_logic_vector(31 downto 0) := (others => '0');
    signal sh_rdata_cpu   : std_logic_vector(31 downto 0) := (others => '0');
    signal sh_scfail_reg  : std_logic := '0';
    signal core_read_data : std_logic_vector(31 downto 0);
    signal mem_ready_sh   : std_logic;
    signal lr_sc_bus      : std_logic_vector(1 downto 0);

    -- Registered tile boundary
    signal sh_req_int     : std_logic;
    signal sh_lrsc_int    : std_logic_vector(1 downto 0);
    signal amo_lock_int   : std_logic;
    signal bnd_req_r      : std_logic := '0';
    signal bnd_we_r       : std_logic_vector(3 downto 0) := (others => '0');
    signal bnd_addr_r     : std_logic_vector(SH_AW-1 downto 0) := (others => '0');
    signal bnd_wdata_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal bnd_lrsc_r     : std_logic_vector(1 downto 0) := "00";
    signal bnd_lock_r     : std_logic := '0';
    signal bnd_gnt_r      : std_logic := '0';
    signal bnd_done_r     : std_logic := '0';
    signal bnd_rdata_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal bnd_scfail_r   : std_logic := '0';
    signal bnd_resvvld_r  : std_logic := '1';
    signal bnd_msip_r     : std_logic := '0';
    signal bnd_mtip_r     : std_logic := '0';
    signal bnd_meip_r     : std_logic := '0';
    signal bnd_haltreq_r  : std_logic := '0';
    signal bnd_rsthalt_r  : std_logic := '0';
    signal dbg_halted_int : std_logic;
    signal bnd_halted_r   : std_logic := '0';

    -- External TCM port registers
    signal tx_req_r   : std_logic := '0';
    signal tx_addr_r  : std_logic_vector(10 downto 0) := (others => '0');
    signal tx_rdata_r : std_logic_vector(31 downto 0) := (others => '0');
    signal tx_done_r  : std_logic := '0';

    -- External TCM port states
    constant TX_IDLE   : std_logic_vector(1 downto 0) := "00";
    constant TX_SETTLE : std_logic_vector(1 downto 0) := "01";
    constant TX_READ   : std_logic_vector(1 downto 0) := "11";
    constant TX_LATCH  : std_logic_vector(1 downto 0) := "10";
    signal tx_state    : std_logic_vector(1 downto 0) := TX_IDLE;

    -- External TCM port control
    signal tx_sel     : std_logic := '0';
    signal tx_served  : std_logic := '0';
    signal tx_busy    : std_logic;
    signal tx_ext_clk : std_logic;
    signal tx_clk_en  : std_logic;
    signal tx_cen     : std_logic;

    -- TCM pins
    signal ram_clk  : std_logic;
    signal ram_cen  : std_logic;
    signal ram_wen  : std_logic_vector(3 downto 0);
    signal ram_gwen : std_logic;
    signal ram_a    : std_logic_vector(10 downto 0);
    signal ram_d    : std_logic_vector(31 downto 0);
    signal tcm_q    : std_logic_vector(31 downto 0);

    -- Copy of the TCM output
    signal tcm_q_shadow : std_logic_vector(31 downto 0) := (others => '0');
    signal tcm_q_arm    : std_logic := '0';
    signal tcm_q_ack    : std_logic := '0';
    signal tcm_q_hold   : std_logic;
begin
    -- === Reset release ===
    -- Asserts at once. The release takes two clock edges, so the arrival time of resetn does not matter.
    rst_sync_proc: process (clk, resetn)
    begin
        if resetn = '0' then
            rst_meta <= '0';
            rst_n    <= '0';
        elsif rising_edge(clk) then
            rst_meta <= '1';
            rst_n    <= rst_meta;
        end if;
    end process;

    -- === Registered tile boundary ===
    -- Shared-window requests going out
    bnd_out: process (clk, rst_n)
    begin
        if rst_n = '0' then
            bnd_req_r   <= '0';
            bnd_we_r    <= (others => '0');
            bnd_addr_r  <= (others => '0');
            bnd_wdata_r <= (others => '0');
            bnd_lrsc_r  <= "00";
            bnd_lock_r  <= '0';
        elsif rising_edge(clk) then
            bnd_req_r   <= sh_req_int;
            bnd_we_r    <= sh_we_lanes;
            bnd_addr_r  <= data_addr(SH_AW+1 downto 2);
            bnd_wdata_r <= write_word;
            bnd_lrsc_r  <= sh_lrsc_int;
            bnd_lock_r  <= amo_lock_int;
        end if;
    end process;

    -- Boundary outputs
    sh_req     <= bnd_req_r;
    sh_we      <= bnd_we_r;
    sh_addr    <= bnd_addr_r;
    sh_wdata   <= bnd_wdata_r;
    sh_lrsc    <= bnd_lrsc_r;
    sh_lock    <= bnd_lock_r;
    dbg_halted <= bnd_halted_r;

    -- Shared-window replies and interrupts coming in
    bnd_in: process (clk, rst_n)
    begin
        if rst_n = '0' then
            bnd_gnt_r     <= '0';
            bnd_done_r    <= '0';
            bnd_rdata_r   <= (others => '0');
            bnd_scfail_r  <= '0';
            bnd_resvvld_r <= '1';
            bnd_msip_r    <= '0';
            bnd_mtip_r    <= '0';
            bnd_meip_r    <= '0';
        elsif rising_edge(clk) then
            bnd_gnt_r     <= sh_gnt;
            bnd_done_r    <= sh_done;
            bnd_rdata_r   <= sh_rdata;
            bnd_scfail_r  <= sh_scfail;
            bnd_resvvld_r <= sh_resv_valid;
            bnd_msip_r    <= msip_in;
            bnd_mtip_r    <= mtip_in;
            bnd_meip_r    <= meip_in;
        end if;
    end process;

    -- Debug signals
    gen_dbg_bnd: if ENABLE_DEBUG generate
        bnd_dbg: process (clk, rst_n)
        begin
            if rst_n = '0' then
                bnd_haltreq_r <= '0';
                bnd_rsthalt_r <= '0';
                bnd_halted_r  <= '0';
            elsif rising_edge(clk) then
                bnd_haltreq_r <= dbg_haltreq;
                bnd_rsthalt_r <= dbg_resethaltreq;
                bnd_halted_r  <= dbg_halted_int;
            end if;
        end process;
    end generate;

    -- Debug signals tied off
    gen_dbg_bnd_off: if not ENABLE_DEBUG generate
        bnd_haltreq_r <= '0';
        bnd_rsthalt_r <= '0';
        bnd_halted_r  <= '0';
    end generate;

    -- External TCM requests coming in
    bnd_tcm_ext: process (clk, rst_n)
    begin
        if rst_n = '0' then
            tx_req_r  <= '0';
            tx_addr_r <= (others => '0');
        elsif rising_edge(clk) then
            tx_req_r  <= tcm_ext_req;
            tx_addr_r <= tcm_ext_addr;
        end if;
    end process;

    -- === Interrupts and core reset ===
    -- Interrupt lines into the core
    tile_irq_proc: tile_irq_vec <= (
        IRQB_EXT_MEIP   => bnd_meip_r,
        IRQB_CLINT_MSIP => bnd_msip_r,
        IRQB_CLINT_MTIP => bnd_mtip_r,
        others          => '0'
    );

    -- Holds the core in reset until its first shared-window fetch
    core_rst_stretch: process (clk, rst_n)
    begin
        if rst_n = '0' then
            boot_fetched <= '0';
        elsif rising_edge(clk) then
            if sh_dphase = '1' then
                boot_fetched <= '1';
            end if;
        end if;
    end process;
    resetn_core <= boot_fetched;

    -- === Core and address decoder ===
    -- Processor core
    core: vesta
        generic map (
            PC_RST_VAL        => PC_RST_VAL,
            NUM_IRQS          => NUM_IRQS,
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
            ENABLE_DEBUG      => ENABLE_DEBUG,
            DEBUG_ENTRY_ADDR  => DEBUG_ENTRY_ADDR
        )
        port map (
            clk              => clk,
            resetn           => resetn_core,
            sleep            => sleep,
            clk_cpu          => clk_cpu,
            hart_id          => hart_id,
            data_addr        => data_addr,
            wen              => wen_re,
            write_data       => write_word,
            read_data        => core_read_data,
            mask             => mask,
            mem_ready        => mem_ready_sh,
            lr_sc_bus        => lr_sc_bus,
            sc_fail_ext      => sh_scfail_reg,
            resv_valid_ext   => bnd_resvvld_r,
            amo_lock         => amo_lock_int,
            irq_vector       => tile_irq_vec,
            irq_priority     => TILE_IRQ_PRI,
            irq_en           => TILE_IRQ_EN,
            irq_recursion_en => '0',
            isr_ret          => open,
            dbg_haltreq      => bnd_haltreq_r,
            dbg_resethaltreq => bnd_rsthalt_r,
            dbg_halted       => dbg_halted_int,
            trap_flag        => trap_flag,
            a0               => a0
        );

    -- Decodes TCM and flash addresses
    adddec0: entity work.adddec
        generic map (
            ENABLE_FLASH_EXTENDED_MEM => true,
            SH_AW                     => SH_AW
        )
        port map (
            clk           => clk_cpu,
            resetn        => rst_n,
            wen           => wen_re,
            data_addr     => data_addr,
            write_word    => write_word,
            mask          => mask,
            write_data    => write_data,
            read_data     => read_data,
            mem_addr      => mem_addr,
            mab_out       => flash_mab,
            wen_fe        => wen_fe,
            GWEN          => GWEN,
            mem_en        => mem_en,
            clk_mem       => clk_mem,
            mem_en_flash  => flash_mem_en,
            clk_mem_flash => flash_clk_mem,
            mem_dout      => mem_dout,
            flash_dout    => flash_dout
        );

    -- === Shared window ===
    -- Must stay the exact complement of adddec's flash decode.
    sh_sel <= '1' when data_addr(31 downto SH_AW+2) = SH_WIN_ZERO
                   and not (data_addr(SH_AW+1 downto 16) = SH_TCM_ZERO
                            and data_addr(15 downto 14) = "10")
                   else '0';

    -- Captures each completed access
    sh_handshake: process (clk, rst_n)
    begin
        if rst_n = '0' then
            sh_acked      <= '0';
            sh_acked_we   <= (others => '0');
            sh_acked_addr <= (others => '0');
            sh_rdata_reg  <= (others => '0');
            sh_scfail_reg <= '0';
        elsif rising_edge(clk) then
            if sh_sel = '0' then
                sh_acked      <= '0';
                sh_scfail_reg <= '0';
            elsif bnd_done_r = '1' then
                sh_acked      <= '1';
                sh_acked_we   <= sh_we_lanes;
                sh_acked_addr <= data_addr(SH_AW+1 downto 2);
                sh_rdata_reg  <= bnd_rdata_r;
                sh_scfail_reg <= bnd_scfail_r;
            end if;
        end if;
    end process;

    -- Byte lanes written
    sh_we_lanes <= not wen_re when sh_sel = '1' else (others => '0');

    -- The captured reply belongs to the current access
    sh_ack_ok <= '1' when sh_acked = '1' and sh_acked_we = sh_we_lanes
                      and sh_acked_addr = data_addr(SH_AW+1 downto 2) else '0';

    -- Requests to the shared bus
    sh_req_int  <= sh_sel and not sh_ack_ok and rst_n;
    sh_lrsc_int <= lr_sc_bus when sh_sel = '1' else "00";

    -- Stalls the core during a shared access or an external TCM read
    mem_ready_sh <= (not sh_sel or sh_ack_ok) and not tx_busy;

    -- sh_rdata_cpu serves execution from the shared window: the next completion would overwrite sh_rdata_reg mid-cycle.
    sh_dphase_reg: process (clk_cpu, rst_n)
    begin
        if rst_n = '0' then
            sh_dphase    <= '0';
            sh_rdata_cpu <= (others => '0');
        elsif rising_edge(clk_cpu) then
            sh_dphase    <= sh_sel;
            sh_rdata_cpu <= sh_rdata_reg;
        end if;
    end process;

    -- Read data into the core
    core_read_data <= nop          when resetn_core = '0' else
                      sh_rdata_cpu when sh_dphase = '1'   else read_data;

    -- Unused memory slots
    mem_dout(0) <= (others => '0');
    mem_dout(2) <= (others => '0');

    -- === External TCM port ===
    -- Reads one TCM word per request
    tx_port_fsm: process (clk, rst_n)
    begin
        if rst_n = '0' then
            tx_state   <= TX_IDLE;
            tx_sel     <= '0';
            tx_served  <= '0';
            tx_rdata_r <= (others => '0');
            tx_done_r  <= '0';
        elsif rising_edge(clk) then
            tx_done_r <= '0';
            case tx_state is
                when TX_SETTLE =>
                    tx_state <= TX_READ;
                when TX_READ =>
                    tx_state <= TX_LATCH;
                when TX_LATCH =>
                    tx_rdata_r <= tcm_q;
                    tx_done_r  <= '1';
                    tx_sel     <= '0';
                    tx_served  <= '1';
                    tx_state   <= TX_IDLE;
                when others =>
                    tx_sel <= '0';
                    if tx_req_r = '1' and tx_served = '0' then
                        tx_state <= TX_SETTLE;
                        tx_sel   <= '1';
                    end if;
            end case;
            if tx_req_r = '0' then
                tx_served <= '0';
            end if;
        end if;
    end process;

    -- External port needs the TCM
    tx_busy <= tx_req_r or tx_sel;

    -- Enables for the external read
    tx_clk_en <= '1' when tx_state = TX_READ else '0';
    tx_cen    <= '0' when tx_state = TX_READ else '1';

    -- TCM clock for the external read
    cg_tcm_ext: entity work.ClkGate
        port map (
            ClkIn  => clk,
            En     => tx_clk_en,
            ClkOut => tx_ext_clk
        );

    -- TCM pins, from the external port or the core
    ram_clk  <= tx_ext_clk when tx_sel = '1' else clk_mem(1);
    ram_cen  <= tx_cen     when tx_sel = '1' else mem_en(1);
    ram_wen  <= "1111"     when tx_sel = '1' else wen_fe;
    ram_gwen <= '1'        when tx_sel = '1' else GWEN;
    ram_a    <= tx_addr_r  when tx_sel = '1' else mem_addr(10 downto 0);
    ram_d    <= (others => '0') when tx_sel = '1' else write_data;

    -- An external read destroys the RAM Q the stalled core still needs, so a copy is held until the core resumes.
    tcm_q_shadow_reg: process (clk, rst_n)
    begin
        if rst_n = '0' then
            tcm_q_arm    <= '0';
            tcm_q_shadow <= (others => '0');
        elsif rising_edge(clk) then
            if tx_busy = '1' and tcm_q_arm = tcm_q_ack then
                tcm_q_arm <= not tcm_q_arm;
            end if;
            if tcm_q_hold = '0' then
                tcm_q_shadow <= tcm_q;
            end if;
        end if;
    end process;

    -- Marks the copy as used when the core runs again
    tcm_q_ack_reg: process (clk_cpu, rst_n)
    begin
        if rst_n = '0' then
            tcm_q_ack <= '0';
        elsif rising_edge(clk_cpu) then
            tcm_q_ack <= tcm_q_arm;
        end if;
    end process;

    -- The core reads the copy while it is held
    tcm_q_hold <= tcm_q_arm xor tcm_q_ack;

    mem_dout(1) <= tcm_q_shadow when tcm_q_hold = '1' else tcm_q;

    -- External port outputs
    tcm_ext_rdata <= tx_rdata_r;
    tcm_ext_done  <= tx_done_r;

    -- === TCM ===
    -- Private memory of the hart
    ram0: entity work.sram1p8k_hvt_pg
        port map (
            Q    => tcm_q,
            CLK  => ram_clk,
            CEN  => ram_cen,
            WEN  => ram_wen,
            A    => ram_a,
            D    => ram_d,
            EMA  => "000",
            GWEN => ram_gwen,
            RETN => tcm_retn,
            PGEN => tcm_pgen
        );

    -- Checks that the memory map matches the TCM size
    assert RamSize = 8192
        report "hart_tile: MemoryMap RamSize = " & integer'image(RamSize)
             & " but ram0 is the 8 KiB sram1p8k_hvt_pg macro. Swap the entity and "
             & "the A width, or set memory.tcmSizePerHart = 8192."
        severity failure;
end architecture;
