-- VestaRV: retire-event trace writer for lockstep co-simulation, one ASCII file per hart
-- A pure observer: no output ports, elaborated only when TRACE_ENABLE is set; it logs what committed, sampled on
-- clk_cpu.
-- Restricted to VHDL-2002 and std.textio.
library ieee;
use ieee.std_logic_1164.all;
use std.textio.all;
use work.constants.all;

entity vesta_tracer is
    generic (
        TRACE_FILE        : string := "vesta_trace";
        ENABLE_PMP        : boolean := false;
        ENABLE_COMPRESSED : boolean := true;
        TRAPSTORE_LIMIT   : natural := 8;
        STATE_COUNT       : natural := 0
    );
    port (
        clk_cpu          : in  std_logic;
        resetn           : in  std_logic;
        hart_id          : in  std_logic_vector(XLEN-1 downto 0);
        -- cpu_state'pos(current_state)
        state            : in  natural;
        next_state       : in  natural;

        -- Program counter and instruction words
        pc               : in  std_logic_vector(XLEN-1 downto 0);
        instr            : in  std_logic_vector(ILEN-1 downto 0);
        instr_curr       : in  std_logic_vector(ILEN-1 downto 0);
        instr_lower_half : in  std_logic_vector(15 downto 0);
        quadrant_upper   : in  std_logic_vector(1 downto 0);
        quadrant_lower   : in  std_logic_vector(1 downto 0);
        repeat_if        : in  std_logic;

        -- Register and stack-pointer writes
        reg_write        : in  std_logic;
        rd_addr          : in  std_logic_vector(4 downto 0);
        rd_data          : in  std_logic_vector(XLEN-1 downto 0);
        sp_write_en      : in  std_logic;
        sp_write_data    : in  std_logic_vector(XLEN-1 downto 0);
        stack_pointer    : in  std_logic_vector(XLEN-1 downto 0);

        -- Memory access
        data_addr        : in  std_logic_vector(XLEN-1 downto 0);
        wen              : in  std_logic_vector(XLEN_BYTES-1 downto 0);
        write_data       : in  std_logic_vector(XLEN-1 downto 0);
        mem_access_instr : in  std_logic;
        funct3           : in  std_logic_vector(2 downto 0);
        sc_fail_ext      : in  std_logic := '0';

        -- CSR and floating-point commits
        csr_addr         : in  std_logic_vector(11 downto 0);
        csr_commit_we    : in  std_logic;
        csr_commit_val   : in  std_logic_vector(XLEN-1 downto 0);
        mstatus_value    : in  std_logic_vector(XLEN-1 downto 0);
        fflags_value     : in  std_logic_vector(XLEN-1 downto 0);
        fp_flags_we      : in  std_logic := '0';
        fp_flags_val     : in  std_logic_vector(4 downto 0) := (others => '0');

        -- Instruction kind and faults
        trap             : in  std_logic;
        ecall_op         : in  std_logic;
        ebreak_op        : in  std_logic;
        mret_op          : in  std_logic;
        isr_ret          : in  std_logic;
        pmp_f_deny_r     : in  std_logic;
        d_fault          : in  std_logic;

        -- Trap details
        trap_pc_val      : in  std_logic_vector(XLEN-1 downto 0);
        trap_cause_val   : in  std_logic_vector(XLEN-1 downto 0);
        trap_value_val   : in  std_logic_vector(XLEN-1 downto 0);
        mtrap_disp_int   : in  std_logic;
        mtrap_disp_code  : in  std_logic_vector(3 downto 0);
        ivt_entry        : in  std_logic_vector(XLEN-1 downto 0)
    );
end entity vesta_tracer;

architecture behav of vesta_tracer is
    -- === Types and constants ===
    -- Same order as cpu_state in vesta.vhd.
    type trace_state_t is (
        ST_INITIALIZE,
        ST_SLEEPING,
        ST_EXECUTE,
        ST_MEMORY_WAIT,
        ST_DIV_WAIT,
        ST_DIV_DONE,
        ST_FPU_FETCH3,
        ST_FPU_WAIT,
        ST_FPU_DONE,
        ST_IRQ_SV,
        ST_IRQ_REST,
        ST_IRQ_JUMP,
        ST_TRAP_STATE,
        ST_MTRAP_SV,
        ST_MTRAP_JUMP,
        ST_MTRAP_RET,
        ST_AMO_READ,
        ST_AMO_WRITEBACK,
        ST_AMO_COMPUTE,
        ST_AMO_WRITE,
        ST_AMO_COMPLETE,
        ST_LR_READ,
        ST_SC_CHECK,
        ST_FENCE_WAIT,
        ST_PAUSE_WAIT,
        ST_WRS_WAIT,
        ST_CBOZ_WRITE,
        ST_CBOZ_GAP,
        ST_ZCM_PUSH_ST,
        ST_ZCM_PUSH_GAP,
        ST_ZCM_POP_LD,
        ST_ZCM_POP_WB,
        ST_ZCM_A0Z,
        ST_ZCM_SP_COMMIT,
        ST_ZCM_RET,
        ST_ZCM_MV1,
        ST_ZCM_MV2,
        ST_ZCM_JT_LD,
        ST_ZCM_JT_WB,
        ST_DBG_SV,
        ST_DBG_JUMP,
        ST_DBG_RET
    );
    constant ST_COUNT : natural := trace_state_t'pos(trace_state_t'high) + 1;

    -- Buffer sizes and hex digits
    constant MAX_RD   : natural         := 16;
    constant MAX_MEM  : natural         := 24;
    constant HEXCHARS : string(1 to 16) := "0123456789abcdef";

    -- Types of the buffers
    subtype word is std_logic_vector(XLEN-1 downto 0);
    type word_arr  is array (natural range <>) of word;
    type addr5_arr is array (natural range <>) of std_logic_vector(4 downto 0);
    type addr2_arr is array (natural range <>) of std_logic_vector(1 downto 0);
    type nat_arr   is array (natural range <>) of natural;
    type bool_arr  is array (natural range <>) of boolean;

    -- Address offset of each byte lane
    constant LANE_ADDR : addr2_arr(0 to 3) := (
        "00",
        "01",
        "10",
        "11"
    );

    -- === Text formatting ===
    -- A nibble holding any metavalue prints as 'x'.
    function hexstr(v : std_logic_vector) return string is
        constant ND     : natural := (v'length + 3) / 4;
        variable padded : std_logic_vector(ND*4-1 downto 0) := (others => '0');
        variable s      : string(1 to ND);
        variable d      : integer;
    begin
        padded(v'length-1 downto 0) := v;
        for i in 0 to ND-1 loop
            d := 0;
            for j in 0 to 3 loop
                if padded(i*4+j) = '1' and d >= 0 then
                    d := d + 2**j;
                elsif padded(i*4+j) /= '0' and padded(i*4+j) /= '1' then
                    d := -1;
                end if;
            end loop;
            if d < 0 then
                s(ND-i) := 'x';
            else
                s(ND-i) := HEXCHARS(d+1);
            end if;
        end loop;
        return s;
    end function;

    -- Natural number as fixed-width hex
    function hexnat(
        n  : natural;
        nd : natural) return string is
        variable s : string(1 to nd);
        variable t : natural := n;
    begin
        for i in 0 to nd-1 loop
            s(nd-i) := HEXCHARS(t mod 16 + 1);
            t := t / 16;
        end loop;
        return s;
    end function;
begin
    -- === Trace process ===
    -- Buffers each instruction and writes it out when it retires
    trace_proc: process(clk_cpu)

        -- File, cycle count and states
        file     f                      : text;
        variable fopened                : boolean := false;
        variable cyc                    : natural := 0;
        variable hstr                   : string(1 to 2);
        variable st, nst                : trace_state_t;

        -- Instruction in flight
        variable iv_valid               : boolean := false;
        variable iv_pc                  : word;
        variable iv_insn                : std_logic_vector(ILEN-1 downto 0);
        variable iv_len                 : natural := ILEN;

        -- Its register writes and memory accesses
        variable rd_n                   : natural := 0;
        variable rd_a                   : addr5_arr(0 to MAX_RD-1);
        variable rd_v                   : word_arr(0 to MAX_RD-1);
        variable mm_n                   : natural := 0;
        variable mm_st                  : bool_arr(0 to MAX_MEM-1);
        variable mm_ad                  : word_arr(0 to MAX_MEM-1);
        variable mm_da                  : word_arr(0 to MAX_MEM-1);
        variable mm_sz                  : nat_arr(0 to MAX_MEM-1);

        -- First load address, and load data still to come
        variable cap_addr               : word;
        variable cap_vld                : boolean := false;
        variable fl_pend                : boolean := false;
        variable fl_idx                 : natural := 0;

        -- Pending CSR commit, interrupt entry and event flags
        variable csr_p                  : boolean := false;
        variable csr_pa                 : std_logic_vector(11 downto 0);
        variable csr_pv                 : word;
        variable t_pend                 : boolean := false;
        variable t_epc                  : word;
        variable wfi_armed              : boolean := false;
        variable ts_count               : natural := 0;
        variable init_seen              : boolean := false;

        -- Values used within one cycle
        variable is_disp, retire, own   : boolean;
        variable sz, lo                 : natural;
        variable dat, ffpost            : word;

        -- Writes one line
        procedure emit(s : string) is
            variable ll : line;
        begin
            write(ll, s);
            writeline(f, ll);
        end procedure;

        -- Every record is "<tag> <hart> <cycle> <fields>".
        procedure rec(
            tag,
            fields : string) is
        begin
            emit(tag & " " & hexstr(hart_id(7 downto 0)) & " " & hexnat(cyc, 8) & " " & fields);
        end procedure;

        -- Records which bits of a value are unknown
        procedure emit_xbits(
            fld : string;
            v   : std_logic_vector) is
            variable a               : std_logic_vector(v'length-1 downto 0) := v;
            variable x_mask, defined : std_logic_vector(v'length-1 downto 0) := (others => '0');
            variable found           : boolean := false;
        begin
            for i in a'range loop
                if a(i) = '1' then
                    defined(i) := '1';
                elsif a(i) /= '0' then
                    x_mask(i) := '1';
                    found := true;
                end if;
            end loop;
            if found then
                rec("# XBITS", fld & " " & hexstr(x_mask) & " " & hexstr(defined));
            end if;
        end procedure;

        -- Register record
        procedure emit_r(
            a : std_logic_vector(4 downto 0);
            v : word) is
        begin
            rec("R", hexstr(iv_pc) & " " & hexstr(iv_insn(iv_len-1 downto 0)) & " " & hexstr(a) & " " & hexstr(v));
            emit_xbits("insn", iv_insn(iv_len-1 downto 0));
            emit_xbits("pc", iv_pc);
            emit_xbits("rd", a);
            emit_xbits("rdval", v);
        end procedure;

        -- CSR record
        procedure emit_c(
            csr : std_logic_vector(11 downto 0);
            v   : word) is
        begin
            rec("C", hexstr(csr) & " " & hexstr(v));
            emit_xbits("csr", csr);
            emit_xbits("val", v);
        end procedure;

        -- Memory record
        procedure emit_m(
            is_st : boolean;
            ad    : word;
            n     : natural;
            dt    : word) is
            variable c : string(1 to 1) := "L";
        begin
            if is_st then
                c := "S";
            end if;
            rec("M", c & " " & hexstr(ad) & " " & hexnat(n, 1) & " " & hexstr(dt));
            emit_xbits("addr", ad);
            emit_xbits("data", dt);
        end procedure;

        -- Buffers a register write
        procedure push_rd(
            a : std_logic_vector(4 downto 0);
            v : word) is
        begin
            rd_a(rd_n) := a;
            rd_v(rd_n) := v;
            rd_n := rd_n + 1;
        end procedure;

        -- Buffers a memory access; load data is filled in later
        procedure push_mem(
            is_st : boolean;
            ad    : word;
            n     : natural;
            dt    : word) is
        begin
            if mm_n < MAX_MEM then
                if not is_st then
                    fl_pend := true;
                    fl_idx  := mm_n;
                end if;
                mm_st(mm_n) := is_st;
                mm_ad(mm_n) := ad;
                mm_sz(mm_n) := n;
                mm_da(mm_n) := dt;
                mm_n := mm_n + 1;
            else
                rec("# BUFOVF", "mem");
            end if;
        end procedure;

        -- Loads first, then stores, each in access order.
        procedure flush_mem is
        begin
            for pass in 0 to 1 loop
                for i in 0 to mm_n-1 loop
                    if mm_st(i) = (pass = 1) then
                        emit_m(mm_st(i), mm_ad(i), mm_sz(i), mm_da(i));
                    end if;
                end loop;
            end loop;
            mm_n := 0;
        end procedure;

        -- Forgets the instruction in flight
        procedure clear_inflight is
        begin
            iv_valid := false;
            rd_n     := 0;
            mm_n     := 0;
            csr_p    := false;
            cap_vld  := false;
        end procedure;
    begin
        if rising_edge(clk_cpu) then
            -- Open the file and write its header
            if not fopened then
                hstr := hexstr(hart_id(7 downto 0));
                file_open(f, TRACE_FILE & "_h" & hstr & ".trace", write_mode);
                fopened := true;
                emit("# vesta_tracer TRACE_ENABLE=true " & TRACE_FILE & " hart=" & hstr);
                emit("# spec v1_retire_enumeration.md rev2 ; format RECORD_FORMAT.md A1-A7,A10,A16,A17");
            end if;

            if resetn = '1' then
                st  := trace_state_t'val(state);
                nst := trace_state_t'val(next_state);

                -- A complete instruction is being dispatched
                is_disp := st = ST_EXECUTE
                           and not (ENABLE_PMP and pmp_f_deny_r = '1')
                           and not (not ENABLE_COMPRESSED and pc(1) = '1')
                           and not (pc(1) = '1' and quadrant_upper = "11" and repeat_if = '0');

                -- Whether the instruction retires in this cycle
                case st is
                    when ST_EXECUTE =>
                        retire := is_disp and trap = '0' and ecall_op = '0' and ebreak_op = '0'
                                  and mret_op = '0' and d_fault = '0'
                                  and (nst = ST_EXECUTE or nst = ST_IRQ_SV or nst = ST_MTRAP_SV or
                                       nst = ST_FENCE_WAIT or nst = ST_DBG_SV);
                    when ST_MEMORY_WAIT =>
                        retire := isr_ret = '0';
                    when ST_SLEEPING =>
                        retire := nst /= ST_SLEEPING and wfi_armed;
                    when ST_PAUSE_WAIT | ST_WRS_WAIT =>
                        retire := nst = ST_EXECUTE;
                    when ST_DIV_DONE | ST_FPU_DONE | ST_LR_READ | ST_SC_CHECK | ST_AMO_WRITE |
                         ST_MTRAP_RET | ST_DBG_RET | ST_ZCM_RET | ST_ZCM_JT_WB =>
                        retire := true;
                    when others =>
                        retire := false;
                end case;

                -- Fill in the data of the last load
                if fl_pend then
                    if fl_idx < mm_n and not mm_st(fl_idx) then
                        mm_da(fl_idx) := instr;
                    else
                        rec("# NODATA", "fill-lost idx " & integer'image(fl_idx));
                    end if;
                    fl_pend := false;
                end if;

                -- Start a new instruction
                if is_disp then
                    clear_inflight;
                    iv_valid := true;
                    iv_pc    := pc;
                    iv_len   := 16;
                    if pc(1) = '1' and repeat_if = '1' then
                        iv_insn := instr(15 downto 0) & instr_lower_half;
                        iv_len  := 32;
                    elsif pc(1) = '0' and quadrant_lower = "11" then
                        iv_insn := instr;
                        iv_len  := 32;
                    elsif pc(1) = '1' and quadrant_upper /= "11" and repeat_if = '0' then
                        iv_insn := x"0000" & instr(31 downto 16);
                    else
                        iv_insn := x"0000" & instr(15 downto 0);
                    end if;
                end if;

                -- A sleeping instruction retires when it wakes
                if st = ST_EXECUTE and nst = ST_SLEEPING then
                    wfi_armed := true;
                end if;

                -- Register and stack-pointer writes
                if reg_write = '1' and rd_addr /= "00000" then
                    if rd_n < MAX_RD then
                        push_rd(rd_addr, rd_data);
                    else
                        rec("# BUFOVF", "rd");
                    end if;
                end if;
                if sp_write_en = '1' and st = ST_ZCM_SP_COMMIT and rd_n < MAX_RD then
                    push_rd("00010", sp_write_data);
                end if;

                -- States whose accesses belong to the instruction
                own := st = ST_EXECUTE or st = ST_SC_CHECK or st = ST_AMO_WRITE or st = ST_CBOZ_WRITE or
                       st = ST_ZCM_PUSH_ST or st = ST_ZCM_POP_LD or st = ST_ZCM_JT_LD;

                -- Loads
                if mem_access_instr = '1' and wen = "1111" then
                    case funct3 is
                        when "000" | "100" => sz := 1;
                        when "001" | "101" => sz := 2;
                        when others        => sz := 4;
                    end case;
                    if st = ST_AMO_READ or st = ST_LR_READ then
                        if not (cap_vld and data_addr = cap_addr) then
                            rec("# ADDRMISMATCH", hexnat(state, 2) & " " & hexstr(cap_addr) & " " & hexstr(data_addr));
                            push_mem(false, data_addr, sz, (others => '0'));
                        end if;
                    elsif st = ST_SC_CHECK then
                        rec("# SCFAILRD", hexstr(data_addr));
                    else
                        if iv_valid and own then
                            push_mem(false, data_addr, sz, (others => '0'));
                        else
                            emit_m(false, data_addr, sz, (others => '0'));
                            rec("# NODATA", "unowned " & hexstr(data_addr));
                        end if;
                        if not cap_vld then
                            cap_addr := data_addr;
                            cap_vld  := true;
                        end if;
                        if st = ST_EXECUTE and isr_ret = '1' then
                            rec("# IRETPHANTOM", hexstr(data_addr));
                        end if;
                    end if;
                end if;

                -- Stack pop of an interrupt return
                if st = ST_MEMORY_WAIT and isr_ret = '1' then
                    if data_addr = stack_pointer then
                        rec("# IRETPOP", hexstr(data_addr));
                    else
                        rec("# IRETPOPBAD", hexstr(data_addr) & " " & hexstr(stack_pointer));
                    end if;
                end if;

                -- Stores: gather the enabled lanes
                if wen /= "1111" then
                    lo  := 0;
                    sz  := 0;
                    dat := (others => '0');
                    for i in 0 to XLEN_BYTES-1 loop
                        if wen(i) = '0' then
                            if sz = 0 then
                                lo := i;
                            end if;
                            sz := sz + 1;
                            dat((i-lo)*8+7 downto (i-lo)*8) := write_data(i*8+7 downto i*8);
                        end if;
                    end loop;
                    if data_addr(1 downto 0) /= LANE_ADDR(lo) then
                        rec("# LANEMISMATCH", hexstr(data_addr) & " " & integer'image(lo));
                    end if;

                    -- Stores outside an instruction get their own record
                    if st = ST_TRAP_STATE then
                        if ts_count < TRAPSTORE_LIMIT then
                            rec("# TRAPSTORE", hexstr(data_addr) & " " & hexnat(sz, 1) & " " & hexstr(dat));
                        elsif ts_count = TRAPSTORE_LIMIT then
                            rec("# TRAPSTORE", "further occurrences suppressed");
                        end if;
                        ts_count := ts_count + 1;
                    elsif st = ST_IRQ_SV then
                        if sp_write_en = '1' and data_addr = sp_write_data then
                            rec("# IRQPUSH", hexstr(data_addr) & " " & hexnat(sz, 1) & " " & hexstr(dat));
                        else
                            rec(
                                "# IRQPUSHBAD",
                                hexstr(data_addr) & " " & hexstr(sp_write_data) & " " & hexnat(sz, 1)
                                    & " " & hexstr(dat) & " spwe " & std_logic'image(sp_write_en));
                        end if;
                    elsif st = ST_SC_CHECK and sc_fail_ext = '1' then
                        rec("# SCGHOST", hexstr(data_addr) & " " & hexnat(sz, 1) & " " & hexstr(dat));
                    else
                        if st = ST_SC_CHECK and sc_fail_ext /= '0' then
                            rec(
                                "# SCGHOSTX",
                                hexstr(data_addr) & " " & hexnat(sz, 1) & " " & hexstr(dat)
                                    & " scfe " & std_logic'image(sc_fail_ext));
                        end if;
                        if iv_valid and own then
                            push_mem(true, data_addr, sz, dat);
                        else
                            emit_m(true, data_addr, sz, dat);
                        end if;
                    end if;
                end if;

                -- Flag and CSR updates must come with a retirement
                if fp_flags_we = '1' and not retire then
                    rec("# FPFLAGSLEAK", hexnat(state, 2) & " " & hexstr(fp_flags_val));
                end if;
                if csr_commit_we = '1' then
                    if retire then
                        csr_p  := true;
                        csr_pa := csr_addr;
                        csr_pv := csr_commit_val;
                    else
                        rec("# CSRLEAK", hexnat(state, 2) & " " & hexstr(csr_addr) & " " & hexstr(csr_commit_val));
                    end if;
                end if;

                -- A fault discards the rest of a sequence
                if (st = ST_CBOZ_WRITE or st = ST_ZCM_PUSH_ST or st = ST_ZCM_POP_LD or st = ST_ZCM_JT_LD) and
                   (nst = ST_TRAP_STATE or nst = ST_MTRAP_SV) then
                    flush_mem;
                    clear_inflight;
                end if;

                -- Write the records of a retired instruction
                if retire then
                    if rd_n = 0 then
                        emit_r("00000", (others => '0'));
                    end if;
                    for i in 0 to rd_n-1 loop
                        emit_r(rd_a(i), rd_v(i));
                    end loop;
                    flush_mem;
                    if st = ST_MTRAP_RET then
                        emit_c(CSR_MSTATUS, mstatus_value);
                    end if;
                    if fp_flags_we = '1' then
                        ffpost := fflags_value;
                        ffpost(4 downto 0) := fflags_value(4 downto 0) or fp_flags_val;
                        emit_c(CSR_FFLAGS, ffpost);
                    end if;
                    if csr_p then
                        emit_c(csr_pa, csr_pv);
                    end if;
                    clear_inflight;
                end if;

                -- Interrupt and trap entries
                if st = ST_IRQ_SV then
                    t_pend := true;
                    t_epc  := write_data;
                end if;
                if st = ST_IRQ_JUMP and t_pend then
                    rec("T", "8000007f " & hexstr(t_epc) & " " & hexstr(ivt_entry) & " 3");
                    t_pend := false;
                end if;
                if st = ST_MTRAP_SV then
                    rec("T", hexstr(trap_cause_val) & " " & hexstr(trap_pc_val) & " " & hexstr(trap_value_val) & " 3");
                end if;
                if nst = ST_TRAP_STATE and st /= ST_TRAP_STATE then
                    rec(
                        "T",
                        hexstr(mtrap_disp_int & "000" & x"000000" & mtrap_disp_code)
                            & " " & hexstr(pc) & " " & hexstr(instr_curr) & " 3");
                end if;

                -- Returns, sleep and wake-up
                if st = ST_MTRAP_RET then
                    rec("X", "mret");
                end if;
                if st = ST_MEMORY_WAIT and isr_ret = '1' then
                    rec("X", "iret");
                end if;
                if st = ST_EXECUTE and nst = ST_SLEEPING then
                    rec("X", "wfi_enter");
                end if;
                if st = ST_SLEEPING and nst /= ST_SLEEPING then
                    if wfi_armed then
                        rec("X", "wfi_wake");
                    else
                        rec("# SLEEPEXIT", "unarmed");
                    end if;
                    wfi_armed := false;
                end if;

                -- First visit to the initial state
                if st = ST_INITIALIZE and not init_seen then
                    rec("# INIT", "INITIALIZE entered");
                    init_seen := true;
                end if;
            end if;
            cyc := cyc + 1;
        end if;
    end process;

    -- === Contract check ===
    -- The state list must match the core's
    assert STATE_COUNT = ST_COUNT
        report "TRACER ORDINAL CONTRACT BROKEN: vesta declares "
             & integer'image(STATE_COUNT) & " cpu_state values, this tracer's "
             & "ST_* table has " & integer'image(ST_COUNT)
             & ". Update the ST_* block AND ST_COUNT in vesta_tracer.vhd."
        severity failure;
end architecture behav;
