-- VestaRV: control and status register file
-- Machine-mode, debug and FP CSRs, trap entry/return state, counters, and the PMP configuration storage.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.constants.all;

entity csr_unit is
    generic (
        isa          : isa_t;
        PMP_ENTRIES  : integer := 16;
        TRACE_ENABLE : boolean := false
    );
    port (
        clk             : in  std_logic;
        resetn          : in  std_logic;

        -- Jump table base and floating-point state
        jvt_value       : out std_logic_vector(31 downto 0);
        fp_flags_we     : in  std_logic := '0';
        fp_flags_val    : in  std_logic_vector(4 downto 0) := (others => '0');
        frm_value       : out std_logic_vector(2 downto 0);
        frm_valid       : out std_logic;
        hart_id         : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');

        -- CSR instruction access
        csr_addr        : in  std_logic_vector(11 downto 0);
        csr_write_data  : in  std_logic_vector(XLEN-1 downto 0);
        csr_op          : in  std_logic_vector(2 downto 0);
        csr_valid       : in  std_logic;
        csr_read_data   : out std_logic_vector(XLEN-1 downto 0);

        -- Counter events
        inst_retired    : in  std_logic;
        ev_bus_stall    : in  std_logic := '0';
        ev_sleep        : in  std_logic := '0';
        ev_trap_entry   : in  std_logic := '0';

        -- Pending interrupts
        irq_msip        : in  std_logic := '0';
        irq_mtip        : in  std_logic := '0';
        irq_meip        : in  std_logic := '0';

        -- Trap entry and return
        trap_entry_we   : in  std_logic := '0';
        trap_pc         : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');
        trap_cause      : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');
        trap_value      : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');
        mret_we         : in  std_logic := '0';

        -- Trap state for the core
        mtvec_value     : out std_logic_vector(XLEN-1 downto 0);
        mepc_value      : out std_logic_vector(XLEN-1 downto 0);
        mstatus_mie     : out std_logic;
        mstatus_mpie    : out std_logic;
        mie_bits        : out std_logic_vector(2 downto 0);
        legacy_mode     : out std_logic;

        -- Privilege state
        priv_mode       : out std_logic;
        status_tw       : out std_logic;
        mcounteren_bits : out std_logic_vector(4 downto 0);
        csr_rs1_zero    : in  std_logic := '0';
        data_priv_m     : out std_logic;
        mret_priv_m     : out std_logic;
        dret_priv_m     : out std_logic;

        -- Debug mode
        dbg_entry_we    : in  std_logic := '0';
        dbg_pc          : in  std_logic_vector(XLEN-1 downto 0) := (others => '0');
        dbg_cause       : in  std_logic_vector(2 downto 0) := (others => '0');
        dbg_ret_we      : in  std_logic := '0';
        debug_mode      : out std_logic;
        dcsr_ebreakm    : out std_logic;
        dcsr_ebreaku    : out std_logic;
        dcsr_step       : out std_logic;
        dpc_value       : out std_logic_vector(XLEN-1 downto 0);

        -- PMP configuration
        pmp_cfg_flat    : out std_logic_vector(127 downto 0);
        pmp_addr_flat   : out std_logic_vector(479 downto 0);

        -- Commit reports for the tracer
        csr_commit_we   : out std_logic;
        csr_commit_val  : out std_logic_vector(XLEN-1 downto 0);
        mstatus_value   : out std_logic_vector(XLEN-1 downto 0);
        fflags_value    : out std_logic_vector(XLEN-1 downto 0)
    );
end entity csr_unit;

architecture behave of csr_unit is
    -- === Constants ===
    -- Supported extensions, as misa reports them
    constant MISA_VALUE : std_logic_vector(XLEN-1 downto 0) := (
        30     => '1',
        20     => bool2sl(isa.umode),
        12     => bool2sl(isa.mul and isa.div),
        8      => '1',
        2      => bool2sl(isa.compressed),
        1      => bool2sl(isa.bitmanip),
        0      => bool2sl(isa.atomics),
        others => '0'
    );

    -- Privilege levels and register masks
    constant MPP_M              : std_logic_vector(1 downto 0)      := "11";
    constant MPP_U              : std_logic_vector(1 downto 0)      := "00";
    constant CSR_ZERO_X         : std_logic_vector(XLEN-1 downto 0) := (others => '0');
    constant MCOUNTINHIBIT_MASK : std_logic_vector(XLEN-1 downto 0) := x"0000001D";
    constant PMP_MAX_ENTRIES    : integer                           := 16;

    -- === Types ===
    -- PMP storage
    type pmp_cfg_array_t  is array (0 to PMP_MAX_ENTRIES-1) of std_logic_vector(7 downto 0);
    type pmp_addr_array_t is array (0 to PMP_MAX_ENTRIES-1) of std_logic_vector(29 downto 0);

    -- === Signal declarations ===
    -- Counters and their events
    signal mcycle          : std_logic_vector(63 downto 0);
    signal minstret        : std_logic_vector(63 downto 0);
    signal hpm3            : std_logic_vector(63 downto 0);
    signal hpm4            : std_logic_vector(63 downto 0);
    signal mhpmevent3      : std_logic_vector(XLEN-1 downto 0);
    signal mhpmevent4      : std_logic_vector(XLEN-1 downto 0);
    signal mcountinhibit   : std_logic_vector(XLEN-1 downto 0);
    signal prev_stall      : std_logic;
    signal prev_trap       : std_logic;

    -- Table-jump and floating-point registers
    signal jvt             : std_logic_vector(XLEN-1 downto 0);
    signal fp_csr          : std_logic_vector(7 downto 0);

    -- Trap and privilege registers
    signal mst_mie         : std_logic;
    signal mst_mpie        : std_logic;
    signal mst_mpp         : std_logic_vector(1 downto 0);
    signal mst_tw          : std_logic;
    signal mst_mprv        : std_logic;
    signal mtvec_base      : std_logic_vector(31 downto 2);
    signal mie_msie        : std_logic;
    signal mie_mtie        : std_logic;
    signal mie_meie        : std_logic;
    signal mscratch        : std_logic_vector(XLEN-1 downto 0);
    signal mepc_r          : std_logic_vector(31 downto 1);
    signal mcause_int      : std_logic;
    signal mcause_code     : std_logic_vector(3 downto 0);
    signal mtval_r         : std_logic_vector(XLEN-1 downto 0);
    signal mtrapctl_legacy : std_logic;
    signal priv_m          : std_logic;
    signal mcounteren_r    : std_logic_vector(4 downto 0);

    -- Debug registers
    signal dcsr_ebreakm_r  : std_logic;
    signal dcsr_ebreaku_r  : std_logic;
    signal dcsr_step_r     : std_logic;
    signal dcsr_cause_r    : std_logic_vector(2 downto 0);
    signal dcsr_prv_r      : std_logic_vector(1 downto 0);
    signal dpc_r           : std_logic_vector(31 downto 1);
    signal dscratch0_r     : std_logic_vector(XLEN-1 downto 0);
    signal dscratch1_r     : std_logic_vector(XLEN-1 downto 0);
    signal debug_mode_r    : std_logic;

    -- PMP registers
    signal pmp_cfg         : pmp_cfg_array_t;
    signal pmp_addr        : pmp_addr_array_t;

    -- CSR access path
    signal csr_write_en    : std_logic;
    signal csr_read_val    : std_logic_vector(XLEN-1 downto 0);
    signal csr_new_val     : std_logic_vector(XLEN-1 downto 0);
    signal mstatus_read    : std_logic_vector(XLEN-1 downto 0);

    -- === Functions ===
    -- An unsupported mode maps to M, so a bad write never silently drops privilege.
    function mpp_warl(v : std_logic_vector(1 downto 0)) return std_logic_vector is
    begin
        if v = MPP_U then
            return MPP_U;
        end if;
        return MPP_M;
    end function;

    -- Clears reserved bits and refuses write-only regions
    function pmp_cfg_warl(v : std_logic_vector(7 downto 0)) return std_logic_vector is
    begin
        return v(7) & "00" & v(4 downto 2) & (v(1) and v(0)) & v(0);
    end function;

    -- A locked TOR entry also locks the address below it.
    function pmp_addr_writable(
        own_cfg  : std_logic_vector(7 downto 0);
        next_cfg : std_logic_vector(7 downto 0)) return boolean is
    begin
        return own_cfg(7) = '0' and
               not (next_cfg(7) = '1' and next_cfg(4 downto 3) = PMP_A_TOR);
    end function;

    -- Must list exactly the addresses the write case below stores.
    function csr_addr_stores(a : std_logic_vector(11 downto 0)) return boolean is
    begin
        case a is
            when CSR_MCYCLE | CSR_MCYCLEH | CSR_MINSTRET | CSR_MINSTRETH =>
                return true;
            when CSR_MHPMEVENT3 | CSR_MHPMEVENT4 | CSR_MHPMCOUNTER3 | CSR_MHPMCOUNTER3H |
                 CSR_MHPMCOUNTER4 | CSR_MHPMCOUNTER4H | CSR_MCOUNTINHIBIT =>
                return isa.zihpm;
            when CSR_JVT =>
                return isa.zcmt;
            when CSR_FFLAGS | CSR_FRM | CSR_FCSR =>
                return isa.zfinx;
            when CSR_MSTATUS | CSR_MTVEC | CSR_MIE | CSR_MSCRATCH |
                 CSR_MEPC | CSR_MCAUSE | CSR_MTVAL | CSR_MTRAPCTL =>
                return isa.trapcsr;
            when CSR_MCOUNTEREN =>
                return isa.umode;
            when CSR_DCSR | CSR_DPC | CSR_DSCRATCH0 | CSR_DSCRATCH1 =>
                return isa.debug;
            when CSR_PMPCFG0 | CSR_PMPCFG1 | CSR_PMPCFG2 | CSR_PMPCFG3 |
                 CSR_PMPADDR0 | CSR_PMPADDR1 | CSR_PMPADDR2 | CSR_PMPADDR3 |
                 CSR_PMPADDR4 | CSR_PMPADDR5 | CSR_PMPADDR6 | CSR_PMPADDR7 |
                 CSR_PMPADDR8 | CSR_PMPADDR9 | CSR_PMPADDR10 | CSR_PMPADDR11 |
                 CSR_PMPADDR12 | CSR_PMPADDR13 | CSR_PMPADDR14 | CSR_PMPADDR15 =>
                return isa.pmp;
            when others =>
                return false;
        end case;
    end function;

    -- ev(1) stalled cycle, ev(2) bus grant, ev(3) sleep cycle, ev(4) trap entry.
    function hpm_fires(
        sel : std_logic_vector(XLEN-1 downto 0);
        ev  : std_logic_vector(4 downto 1)) return boolean is
    begin
        case sel is
            when x"00000001" => return ev(1) = '1';
            when x"00000002" => return ev(2) = '1';
            when x"00000003" => return ev(3) = '1';
            when x"00000004" => return ev(4) = '1';
            when others      => return false;
        end case;
    end function;
begin
    -- === CSR read and write values ===
    -- Set/clear forms with a zero rs1/uimm field must not write.
    csr_write_en <= csr_valid when csr_op(1 downto 0) = "01" or csr_rs1_zero = '0' else '0';

    -- mstatus as software reads it
    mstatus_read <= (
        21     => mst_tw,
        17     => mst_mprv,
        12     => mst_mpp(1),
        11     => mst_mpp(0),
        7      => mst_mpie,
        3      => mst_mie,
        others => '0'
    );

    -- Read value of the addressed CSR
    process(
        csr_addr,
        mcycle,
        minstret,
        hart_id,
        hpm3,
        hpm4,
        mhpmevent3,
        mhpmevent4,
        mcountinhibit,
        jvt,
        fp_csr,
        mstatus_read,
        mtvec_base,
        mie_msie,
        mie_mtie,
        mie_meie,
        mscratch,
        mepc_r,
        mcause_int,
        mcause_code,
        mtval_r,
        mtrapctl_legacy,
        irq_msip,
        irq_mtip,
        irq_meip,
        mcounteren_r,
        dcsr_ebreakm_r,
        dcsr_ebreaku_r,
        dcsr_step_r,
        dcsr_cause_r,
        dcsr_prv_r,
        dpc_r,
        dscratch0_r,
        dscratch1_r,
        pmp_cfg,
        pmp_addr)
    begin
        case csr_addr is
            when CSR_MHARTID                           => csr_read_val <= hart_id;
            when CSR_MISA                              => csr_read_val <= MISA_VALUE;
            when CSR_JVT                               => csr_read_val <= jvt;
            when CSR_FFLAGS                            => csr_read_val <= pad(fp_csr(4 downto 0));
            when CSR_FRM                               => csr_read_val <= pad(fp_csr(7 downto 5));
            when CSR_FCSR                              => csr_read_val <= pad(fp_csr);

            -- Counters and their controls
            when CSR_MCYCLE | CSR_CYCLE                => csr_read_val <= mcycle(31 downto 0);
            when CSR_MCYCLEH | CSR_CYCLEH              => csr_read_val <= mcycle(63 downto 32);
            when CSR_MINSTRET | CSR_INSTRET            => csr_read_val <= minstret(31 downto 0);
            when CSR_MINSTRETH | CSR_INSTRETH          => csr_read_val <= minstret(63 downto 32);
            when CSR_MHPMEVENT3                        => csr_read_val <= mhpmevent3;
            when CSR_MHPMEVENT4                        => csr_read_val <= mhpmevent4;
            when CSR_MHPMCOUNTER3 | CSR_HPMCOUNTER3    => csr_read_val <= hpm3(31 downto 0);
            when CSR_MHPMCOUNTER3H | CSR_HPMCOUNTER3H  => csr_read_val <= hpm3(63 downto 32);
            when CSR_MHPMCOUNTER4 | CSR_HPMCOUNTER4    => csr_read_val <= hpm4(31 downto 0);
            when CSR_MHPMCOUNTER4H | CSR_HPMCOUNTER4H  => csr_read_val <= hpm4(63 downto 32);
            when CSR_MCOUNTINHIBIT                     => csr_read_val <= mcountinhibit;
            when CSR_MCOUNTEREN                        => csr_read_val <= pad(mcounteren_r);

            -- Trap handling
            when CSR_MSTATUS                           => csr_read_val <= mstatus_read;
            when CSR_MTVEC                             => csr_read_val <= mtvec_base & "00";
            when CSR_MIE =>
                csr_read_val <= (
                    11     => mie_meie,
                    7      => mie_mtie,
                    3      => mie_msie,
                    others => '0'
                );
            when CSR_MIP =>
                if isa.trapcsr then
                    csr_read_val <= (
                        11     => irq_meip,
                        7      => irq_mtip,
                        3      => irq_msip,
                        others => '0'
                    );
                else
                    csr_read_val <= CSR_ZERO_X;
                end if;
            when CSR_MSCRATCH                          => csr_read_val <= mscratch;
            when CSR_MEPC                              => csr_read_val <= mepc_r & '0';
            when CSR_MCAUSE                            => csr_read_val <= mcause_int & "000" & x"000000" & mcause_code;
            when CSR_MTVAL                             => csr_read_val <= mtval_r;
            when CSR_MTRAPCTL                          => csr_read_val <= (
                0      => mtrapctl_legacy,
                others => '0'
            );

            -- Debug
            when CSR_DCSR =>
                csr_read_val <= x"4000" & dcsr_ebreakm_r & "00" & dcsr_ebreaku_r & "000" &
                                dcsr_cause_r & "000" & dcsr_step_r & dcsr_prv_r;
            when CSR_DPC                               => csr_read_val <= dpc_r & '0';
            when CSR_DSCRATCH0                         => csr_read_val <= dscratch0_r;
            when CSR_DSCRATCH1                         => csr_read_val <= dscratch1_r;

            -- PMP
            when CSR_PMPCFG0                           => csr_read_val <= pmp_cfg(3) & pmp_cfg(2) &
                                                                          pmp_cfg(1) & pmp_cfg(0);
            when CSR_PMPCFG1                           => csr_read_val <= pmp_cfg(7) & pmp_cfg(6) &
                                                                          pmp_cfg(5) & pmp_cfg(4);
            when CSR_PMPCFG2                           => csr_read_val <= pmp_cfg(11) & pmp_cfg(10) &
                                                                          pmp_cfg(9) & pmp_cfg(8);
            when CSR_PMPCFG3                           => csr_read_val <= pmp_cfg(15) & pmp_cfg(14) &
                                                                          pmp_cfg(13) & pmp_cfg(12);
            when CSR_PMPADDR0                          => csr_read_val <= "00" & pmp_addr(0);
            when CSR_PMPADDR1                          => csr_read_val <= "00" & pmp_addr(1);
            when CSR_PMPADDR2                          => csr_read_val <= "00" & pmp_addr(2);
            when CSR_PMPADDR3                          => csr_read_val <= "00" & pmp_addr(3);
            when CSR_PMPADDR4                          => csr_read_val <= "00" & pmp_addr(4);
            when CSR_PMPADDR5                          => csr_read_val <= "00" & pmp_addr(5);
            when CSR_PMPADDR6                          => csr_read_val <= "00" & pmp_addr(6);
            when CSR_PMPADDR7                          => csr_read_val <= "00" & pmp_addr(7);
            when CSR_PMPADDR8                          => csr_read_val <= "00" & pmp_addr(8);
            when CSR_PMPADDR9                          => csr_read_val <= "00" & pmp_addr(9);
            when CSR_PMPADDR10                         => csr_read_val <= "00" & pmp_addr(10);
            when CSR_PMPADDR11                         => csr_read_val <= "00" & pmp_addr(11);
            when CSR_PMPADDR12                         => csr_read_val <= "00" & pmp_addr(12);
            when CSR_PMPADDR13                         => csr_read_val <= "00" & pmp_addr(13);
            when CSR_PMPADDR14                         => csr_read_val <= "00" & pmp_addr(14);
            when CSR_PMPADDR15                         => csr_read_val <= "00" & pmp_addr(15);
            when others                                => csr_read_val <= CSR_ZERO_X;
        end case;
    end process;

    -- Value after a write, set or clear
    with csr_op select
        csr_new_val <= csr_write_data                       when CSRRW_FN3 | CSRRWI_FN3,
                       csr_read_val or csr_write_data       when CSRRS_FN3 | CSRRSI_FN3,
                       csr_read_val and not csr_write_data  when CSRRC_FN3 | CSRRCI_FN3,
                       csr_read_val                         when others;

    -- === CSR registers ===
    -- In each process below later assignments win: hardware updates, CSR writes, then trap and debug strobes.
    counters: process(clk, resetn)
    begin
        if resetn = '0' then
            mcycle   <= (others => '0');
            minstret <= (others => '0');
        elsif rising_edge(clk) then
            if mcountinhibit(0) = '0' then
                mcycle <= std_logic_vector(unsigned(mcycle) + 1);
            end if;
            if inst_retired = '1' and mcountinhibit(2) = '0' then
                minstret <= std_logic_vector(unsigned(minstret) + 1);
            end if;
            if csr_write_en = '1' then
                case csr_addr is
                    when CSR_MCYCLE    => mcycle(31 downto 0) <= csr_new_val;
                    when CSR_MCYCLEH   => mcycle(63 downto 32) <= csr_new_val;
                    when CSR_MINSTRET  => minstret(31 downto 0) <= csr_new_val;
                    when CSR_MINSTRETH => minstret(63 downto 32) <= csr_new_val;
                    when others        => null;
                end case;
            end if;
        end if;
    end process;

    -- Programmable event counters
    gen_hpm: if isa.zihpm generate
        process(clk, resetn)
            variable ev : std_logic_vector(4 downto 1);
        begin
            if resetn = '0' then
                hpm3          <= (others => '0');
                hpm4          <= (others => '0');
                mhpmevent3    <= (others => '0');
                mhpmevent4    <= (others => '0');
                mcountinhibit <= (others => '0');
                prev_stall    <= '0';
                prev_trap     <= '0';
            elsif rising_edge(clk) then
                -- Traps and bus grants count once, on their edge
                ev := (ev_trap_entry and not prev_trap) & ev_sleep & (prev_stall and not ev_bus_stall) & ev_bus_stall;
                prev_stall <= ev_bus_stall;
                prev_trap  <= ev_trap_entry;
                if mcountinhibit(3) = '0' and hpm_fires(mhpmevent3, ev) then
                    hpm3 <= std_logic_vector(unsigned(hpm3) + 1);
                end if;
                if mcountinhibit(4) = '0' and hpm_fires(mhpmevent4, ev) then
                    hpm4 <= std_logic_vector(unsigned(hpm4) + 1);
                end if;
                if csr_write_en = '1' then
                    case csr_addr is
                        when CSR_MHPMEVENT3    => mhpmevent3 <= csr_new_val;
                        when CSR_MHPMEVENT4    => mhpmevent4 <= csr_new_val;
                        when CSR_MHPMCOUNTER3  => hpm3(31 downto 0) <= csr_new_val;
                        when CSR_MHPMCOUNTER3H => hpm3(63 downto 32) <= csr_new_val;
                        when CSR_MHPMCOUNTER4  => hpm4(31 downto 0) <= csr_new_val;
                        when CSR_MHPMCOUNTER4H => hpm4(63 downto 32) <= csr_new_val;
                        when CSR_MCOUNTINHIBIT => mcountinhibit <= csr_new_val and MCOUNTINHIBIT_MASK;
                        when others            => null;
                    end case;
                end if;
            end if;
        end process;
    end generate;

    -- Tie-off without event counters
    gen_no_hpm: if not isa.zihpm generate
        hpm3          <= (others => '0');
        hpm4          <= (others => '0');
        mhpmevent3    <= (others => '0');
        mhpmevent4    <= (others => '0');
        mcountinhibit <= (others => '0');
    end generate;

    -- Table-jump base
    gen_jvt: if isa.zcmt generate
        process(clk, resetn)
        begin
            if resetn = '0' then
                jvt <= (others => '0');
            elsif rising_edge(clk) then
                if csr_write_en = '1' and csr_addr = CSR_JVT then
                    jvt <= csr_new_val(31 downto 6) & "000000";
                end if;
            end if;
        end process;
    end generate;
    gen_no_jvt: if not isa.zcmt generate jvt <= (others => '0'); end generate;

    -- Floating-point flags and rounding mode
    gen_fcsr: if isa.zfinx generate
        process(clk, resetn)
        begin
            if resetn = '0' then
                fp_csr <= (others => '0');
            elsif rising_edge(clk) then
                if fp_flags_we = '1' then
                    fp_csr(4 downto 0) <= fp_csr(4 downto 0) or fp_flags_val;
                end if;
                if csr_write_en = '1' then
                    case csr_addr is
                        when CSR_FFLAGS => fp_csr(4 downto 0) <= csr_new_val(4 downto 0);
                        when CSR_FRM    => fp_csr(7 downto 5) <= csr_new_val(2 downto 0);
                        when CSR_FCSR   => fp_csr <= csr_new_val(7 downto 0);
                        when others     => null;
                    end case;
                end if;
            end if;
        end process;
    end generate;
    gen_no_fcsr: if not isa.zfinx generate fp_csr <= (others => '0'); end generate;

    -- Trap setup and handling registers
    gen_trap: if isa.trapcsr generate
        process(clk, resetn)
        begin
            if resetn = '0' then
                mst_mie         <= '0';
                mst_mpie        <= '0';
                mtvec_base      <= (others => '0');
                mie_msie        <= '0';
                mie_mtie        <= '0';
                mie_meie        <= '0';
                mscratch        <= (others => '0');
                mepc_r          <= (others => '0');
                mcause_int      <= '0';
                mcause_code     <= (others => '0');
                mtval_r         <= (others => '0');
                mtrapctl_legacy <= '1';
            elsif rising_edge(clk) then
                -- Software writes
                if csr_write_en = '1' then
                    case csr_addr is
                        when CSR_MSTATUS =>
                            mst_mie  <= csr_new_val(3);
                            mst_mpie <= csr_new_val(7);
                        when CSR_MTVEC    => mtvec_base <= csr_new_val(31 downto 2);
                        when CSR_MIE =>
                            mie_msie <= csr_new_val(3);
                            mie_mtie <= csr_new_val(7);
                            mie_meie <= csr_new_val(11);
                        when CSR_MSCRATCH => mscratch <= csr_new_val;
                        when CSR_MEPC     => mepc_r <= csr_new_val(31 downto 1);
                        when CSR_MCAUSE =>
                            mcause_int  <= csr_new_val(31);
                            mcause_code <= csr_new_val(3 downto 0);
                        when CSR_MTVAL    => mtval_r <= csr_new_val;
                        when CSR_MTRAPCTL => mtrapctl_legacy <= csr_new_val(0);
                        when others       => null;
                    end case;
                end if;

                -- Trap entry and return
                if trap_entry_we = '1' then
                    mepc_r      <= trap_pc(31 downto 1);
                    mcause_int  <= trap_cause(31);
                    mcause_code <= trap_cause(3 downto 0);
                    mtval_r     <= trap_value;
                    mst_mpie    <= mst_mie;
                    mst_mie     <= '0';
                elsif mret_we = '1' then
                    mst_mie  <= mst_mpie;
                    mst_mpie <= '1';
                end if;

                -- Without compressed instructions the PC is word aligned
                if not isa.compressed then
                    mepc_r(1) <= '0';
                end if;
            end if;
        end process;
    end generate;

    -- Tie-off without trap CSRs
    gen_no_trap: if not isa.trapcsr generate
        mst_mie         <= '0';
        mst_mpie        <= '0';
        mtvec_base      <= (others => '0');
        mie_msie        <= '0';
        mie_mtie        <= '0';
        mie_meie        <= '0';
        mscratch        <= (others => '0');
        mepc_r          <= (others => '0');
        mcause_int      <= '0';
        mcause_code     <= (others => '0');
        mtval_r         <= (others => '0');
        mtrapctl_legacy <= '1';
    end generate;

    -- Privilege mode and its mstatus fields
    gen_umode: if isa.umode generate
        process(clk, resetn)
        begin
            if resetn = '0' then
                mst_mpp      <= MPP_M;
                mst_tw       <= '0';
                mst_mprv     <= '0';
                priv_m       <= '1';
                mcounteren_r <= (others => '0');
            elsif rising_edge(clk) then
                if csr_write_en = '1' then
                    case csr_addr is
                        when CSR_MSTATUS =>
                            mst_mpp  <= mpp_warl(csr_new_val(12 downto 11));
                            mst_tw   <= csr_new_val(21);
                            mst_mprv <= csr_new_val(17);
                        when CSR_MCOUNTEREN => mcounteren_r <= csr_new_val(4 downto 0);
                        when others         => null;
                    end case;
                end if;

                -- Trap entry and return change the privilege
                if trap_entry_we = '1' then
                    mst_mpp <= priv_m & priv_m;
                    priv_m  <= '1';
                elsif mret_we = '1' then
                    mst_mpp <= MPP_U;
                    priv_m  <= bool2sl(mst_mpp = MPP_M);
                    if mst_mpp /= MPP_M then
                        mst_mprv <= '0';
                    end if;
                end if;

                -- Debug entry and exit change it too
                if isa.debug and dbg_entry_we = '1' then
                    priv_m <= '1';
                elsif isa.debug and dbg_ret_we = '1' then
                    priv_m <= bool2sl(dcsr_prv_r = MPP_M);
                    if dcsr_prv_r /= MPP_M then
                        mst_mprv <= '0';
                    end if;
                end if;
            end if;
        end process;
    end generate;

    -- Without user mode the core stays in machine mode
    gen_no_umode: if not isa.umode generate
        mst_mpp      <= MPP_M;
        mst_tw       <= '0';
        mst_mprv     <= '0';
        priv_m       <= '1';
        mcounteren_r <= (others => '0');
    end generate;

    -- Debug CSRs
    gen_dcsr: if isa.debug generate
        process(clk, resetn)
        begin
            if resetn = '0' then
                dcsr_ebreakm_r <= '0';
                dcsr_ebreaku_r <= '0';
                dcsr_step_r    <= '0';
                dcsr_cause_r   <= (others => '0');
                dcsr_prv_r     <= MPP_M;
                dpc_r          <= (others => '0');
                dscratch0_r    <= (others => '0');
                dscratch1_r    <= (others => '0');
                debug_mode_r   <= '0';
            elsif rising_edge(clk) then
                if csr_write_en = '1' then
                    case csr_addr is
                        when CSR_DCSR =>
                            dcsr_ebreakm_r <= csr_new_val(15);
                            dcsr_ebreaku_r <= csr_new_val(12);
                            dcsr_step_r    <= csr_new_val(2);
                            dcsr_prv_r     <= mpp_warl(csr_new_val(1 downto 0));
                        when CSR_DPC       => dpc_r <= csr_new_val(31 downto 1);
                        when CSR_DSCRATCH0 => dscratch0_r <= csr_new_val;
                        when CSR_DSCRATCH1 => dscratch1_r <= csr_new_val;
                        when others        => null;
                    end case;
                end if;

                -- Debug entry and exit
                if dbg_entry_we = '1' then
                    dpc_r        <= dbg_pc(31 downto 1);
                    dcsr_cause_r <= dbg_cause;
                    dcsr_prv_r   <= priv_m & priv_m;
                    debug_mode_r <= '1';
                elsif dbg_ret_we = '1' then
                    debug_mode_r <= '0';
                end if;

                -- Fields fixed when an extension is absent
                if not isa.compressed then
                    dpc_r(1) <= '0';
                end if;
                if not isa.umode then
                    dcsr_ebreaku_r <= '0';
                    dcsr_prv_r     <= MPP_M;
                end if;
            end if;
        end process;
    end generate;

    -- Tie-off without debug
    gen_no_dcsr: if not isa.debug generate
        dcsr_ebreakm_r <= '0';
        dcsr_ebreaku_r <= '0';
        dcsr_step_r    <= '0';
        dcsr_cause_r   <= (others => '0');
        dcsr_prv_r     <= MPP_M;
        dpc_r          <= (others => '0');
        dscratch0_r    <= (others => '0');
        dscratch1_r    <= (others => '0');
        debug_mode_r   <= '0';
    end generate;

    -- PMP configuration and addresses
    gen_pmp_csr: if isa.pmp generate
        process(clk, resetn)
            variable next_cfg : std_logic_vector(7 downto 0);
        begin
            if resetn = '0' then
                pmp_cfg  <= (others => (others => '0'));
                pmp_addr <= (others => (others => '0'));
            elsif rising_edge(clk) then
                if csr_write_en = '1' then
                    for i in 0 to PMP_ENTRIES-1 loop
                        -- Locked entries ignore writes
                        if unsigned(csr_addr) = unsigned(CSR_PMPCFG0) + i/4 and pmp_cfg(i)(7) = '0' then
                            pmp_cfg(i) <= pmp_cfg_warl(csr_new_val(8*(i mod 4)+7 downto 8*(i mod 4)));
                        end if;
                        next_cfg := (others => '0');
                        if i < PMP_MAX_ENTRIES-1 then
                            next_cfg := pmp_cfg(i+1);
                        end if;
                        if unsigned(csr_addr) = unsigned(CSR_PMPADDR0) + i and
                           pmp_addr_writable(pmp_cfg(i), next_cfg) then
                            pmp_addr(i) <= csr_new_val(29 downto 0);
                        end if;
                    end loop;
                end if;
            end if;
        end process;
    end generate;

    -- Tie-off without PMP
    gen_no_pmp_csr: if not isa.pmp generate
        pmp_cfg  <= (others => (others => '0'));
        pmp_addr <= (others => (others => '0'));
    end generate;

    -- === Outputs ===
    -- CSR read data and floating-point state
    csr_read_data <= csr_read_val;
    jvt_value     <= jvt;
    frm_value     <= fp_csr(7 downto 5);
    frm_valid     <= '0' when fp_csr(7 downto 5) = "101" or fp_csr(7 downto 5) = "110" or
                              fp_csr(7 downto 5) = "111" else '1';

    -- Trap state
    mtvec_value <= mtvec_base & "00";
    mepc_value  <= mepc_r & '0';
    mstatus_mie <= mst_mie;
    mie_bits    <= mie_meie & mie_mtie & mie_msie;
    legacy_mode <= mtrapctl_legacy;

    -- Privilege state
    priv_mode       <= priv_m;
    status_tw       <= mst_tw;
    mcounteren_bits <= mcounteren_r;
    mstatus_mpie    <= mst_mpie;
    mret_priv_m     <= '1' when mst_mpp = MPP_M else '0';
    dret_priv_m     <= '1' when dcsr_prv_r = MPP_M else '0';

    -- Privilege of data accesses, which MPRV can lower
    data_priv_m     <= priv_m when mst_mprv = '0' or debug_mode_r = '1' else
                       '1' when mst_mpp = MPP_M else
                       '0';

    -- Debug state
    debug_mode   <= debug_mode_r;
    dcsr_ebreakm <= dcsr_ebreakm_r;
    dcsr_ebreaku <= dcsr_ebreaku_r;
    dcsr_step    <= dcsr_step_r;
    dpc_value    <= dpc_r & '0';

    -- PMP registers as flat vectors
    gen_pmp_flat: for i in 0 to PMP_MAX_ENTRIES-1 generate
        pmp_cfg_flat(8*i+7 downto 8*i)     <= pmp_cfg(i);
        pmp_addr_flat(30*i+29 downto 30*i) <= pmp_addr(i);
    end generate;

    -- Commit reports for the tracer
    gen_trc: if TRACE_ENABLE generate
        csr_commit_we  <= csr_write_en when csr_addr_stores(csr_addr) else '0';
        csr_commit_val <= csr_new_val;
        mstatus_value  <= mstatus_read;
        fflags_value   <= pad(fp_csr(4 downto 0));
    end generate;
    gen_trc_off: if not TRACE_ENABLE generate
        csr_commit_we  <= '0';
        csr_commit_val <= (others => '0');
        mstatus_value  <= (others => '0');
        fflags_value   <= (others => '0');
    end generate;
end behave;
